import XCTest
@testable import RuaKey

/// 锁 Records「字数」口径的核心换算（RecordReferences.estimatedCJKChars + 各语言书目参照）。
/// 口径：字数 = 纯字母区按键数量 ÷ 每字上屏键数（scheme 按 fingerprint 画像匹配；日文固定 romaji 比值）。
final class RecordCJKWordsTests: XCTestCase {

    /// 画像 = 某参照分布本身 → match 必然选中该 scheme。
    private func fp(_ letterPercent: [Double], total: Int = 10_000) -> FingerprintStats {
        var f = FingerprintStats()
        f.letterPercent = letterPercent
        f.lifetimeKeystrokes = total
        return f
    }

    func testFlypyProfileIsTwoKeysPerChar() {
        // 小鹤双拼画像 → 2 键/字（用户默认基准）；简繁同口径。
        let stats = fp(FingerprintReference.xh)
        XCTAssertEqual(estimatedCJKChars(letterKeys: 10_000, language: .zhHans, fingerprint: stats), 5_000)
        XCTAssertEqual(estimatedCJKChars(letterKeys: 10_000, language: .zhHant, fingerprint: stats), 5_000)
    }

    func testQuanpinProfileIsThreeKeysPerChar() {
        XCTAssertEqual(estimatedCJKChars(letterKeys: 9_000, language: .zhHans, fingerprint: fp(FingerprintReference.qp)), 3_000)
    }

    func testJapaneseUsesFixedRomajiRatio() {
        // ja 不做 scheme 匹配（无 romaji 参照分布），固定 2.2 键/字——画像取什么都一样。
        XCTAssertEqual(estimatedCJKChars(letterKeys: 2_200, language: .ja, fingerprint: fp(FingerprintReference.en)), 1_000)
        XCTAssertEqual(estimatedCJKChars(letterKeys: 2_200, language: .ja, fingerprint: fp(FingerprintReference.xh)), 1_000)
    }

    func testZeroLetterKeysIsZero() {
        XCTAssertEqual(estimatedCJKChars(letterKeys: 0, language: .zhHans, fingerprint: fp(FingerprintReference.xh)), 0)
    }

    func testEnglishLanguageDoesNotUseCJKCaliber() {
        // 非 CJK 语言不走字数口径（en 的 WORDS 仍由 estimatedWords 提供）。
        XCTAssertEqual(estimatedCJKChars(letterKeys: 10_000, language: .en, fingerprint: fp(FingerprintReference.en)), 0)
    }

    func testEmptyFingerprintDefaultsToFlypyBaseline() {
        // 窗口无画像数据 → 默认双拼基准 2 键/字。
        XCTAssertEqual(estimatedCJKChars(letterKeys: 100, language: .zhHans, fingerprint: FingerprintStats()), 50)
    }

    func testWorksLadderPerLanguage() {
        let chineseLadder: [Double] = [5_000, 16_000, 250_000, 640_000, 730_000]
        XCTAssertEqual(libraryScale(for: .zhHans).works.map(\.value), chineseLadder)
        XCTAssertEqual(libraryScale(for: .zhHant).works.map(\.value), chineseLadder)
        XCTAssertEqual(
            libraryScale(for: .ja).works.map(\.value),
            [8_000, 90_000, 170_000, 300_000, 1_000_000]
        )
        XCTAssertEqual(libraryScale(for: .en).works.count, 5)                       // 英文书单不动
        XCTAssertEqual(libraryScale(for: .en).works.map(\.value), [30_000, 47_000, 77_000, 587_000, 783_000])
    }

    func testLanguageResolution() {
        XCTAssertEqual(RecordLanguage.resolve("zh-Hans"), .zhHans)
        XCTAssertEqual(RecordLanguage.resolve("zh-Hant"), .zhHant)
        XCTAssertEqual(RecordLanguage.resolve("ja"), .ja)
        XCTAssertEqual(RecordLanguage.resolve("en"), .en)
        XCTAssertEqual(RecordLanguage.resolve(nil), .en)
    }
}
