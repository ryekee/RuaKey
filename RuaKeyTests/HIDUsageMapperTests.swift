import XCTest
@testable import RuaKey

final class HIDUsageMapperTests: XCTestCase {

    // MARK: - category

    func testCategoryLetters() {
        for usage in UInt32(0x04)...0x1D {
            XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: usage), .letter, "usage 0x\(String(usage, radix: 16))")
        }
    }

    func testCategoryDigitsIncludingKeypad() {
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x1E), .digit)   // "1"
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x27), .digit)   // "0"
        for usage in UInt32(0x59)...0x62 {   // 小键盘 1–9, 0
            XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: usage), .digit, "keypad usage 0x\(String(usage, radix: 16))")
        }
    }

    func testCategorySpecialKeys() {
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x2A), .backspace)
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x2C), .space)
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x28), .enterKey)
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x58), .enterKey)   // keypad enter
        for usage in UInt32(0xE0)...0xE7 {
            XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: usage), .modifier)
        }
        for usage in UInt32(0x4F)...0x52 {   // 方向键
            XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: usage), .navigation)
        }
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x07, usage: 0x3A), .function)   // F1
    }

    func testCategoryConsumerPage() {
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x0C, usage: 0xE9), .function)   // Vol+
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x0C, usage: 0x41), .other)      // 未知 consumer
    }

    func testCategoryUnknownPageIsOther() {
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0x0B, usage: 0x04), .other)
        XCTAssertEqual(HIDUsageMapper.category(usagePage: 0xFF, usage: 0x03), .other)
    }

    // MARK: - modifier()

    func testModifierMapping() {
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE0), .control)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE4), .control)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE1), .shift)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE5), .shift)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE2), .option)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE6), .option)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE3), .command)
        XCTAssertEqual(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0xE7), .command)
        XCTAssertNil(HIDUsageMapper.modifier(usagePage: 0x07, usage: 0x04))   // 非修饰键
        XCTAssertNil(HIDUsageMapper.modifier(usagePage: 0x0C, usage: 0xE3))   // Consumer 页无修饰键概念
    }

    // MARK: - baseKeyLabel(隐私词表回归测试)

    func testBaseKeyLabelSpotTable() {
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x04), "A")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x27), "0")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x2A), "⌫")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x2C), "␣")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x4C), "⌦")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0x3A), "F1")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: 0xE3), "Left ⌘")
        XCTAssertEqual(HIDUsageMapper.baseKeyLabel(usagePage: 0x0C, usage: 0xE9), "Vol+")
    }

    /// 穷举上界:任何 (page, usage) 的 label 都是有限词表或有界 hex 兜底("0x9F" / "csmr0x1F"),
    /// 绝不可能是自由文本——这是 `baseKey` 字段的隐私边界(§0:词表之外只允许 hex 形式)。
    func testBaseKeyLabelExhaustivelyBounded() {
        for usage in UInt32(0)...0x300 {
            let kb = HIDUsageMapper.baseKeyLabel(usagePage: 0x07, usage: usage)
            XCTAssertFalse(kb.isEmpty)
            XCTAssertLessThanOrEqual(kb.count, 8, "keyboard label too long for usage 0x\(String(usage, radix: 16)): \(kb)")
            let csmr = HIDUsageMapper.baseKeyLabel(usagePage: 0x0C, usage: usage)
            XCTAssertFalse(csmr.isEmpty)
            // consumer 兜底 "csmr0x%X" 在 3 位 hex 时是 9 字符(如 "csmr0x300"),仍是有界兜底
            XCTAssertLessThanOrEqual(csmr.count, 9, "consumer label too long for usage 0x\(String(usage, radix: 16)): \(csmr)")
        }
    }
}
