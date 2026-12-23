import Foundation
import IOKit.hid

enum KeyCategory: String, Codable, Sendable {
    case letter
    case digit
    case backspace
    case space
    case enterKey
    case modifier
    case navigation
    case function
    case other
}

enum Modifier: String, Codable, Sendable, CaseIterable {
    case command, shift, option, control, fn

    var symbol: String {
        switch self {
        case .command: return "⌘"
        case .shift:   return "⇧"
        case .option:  return "⌥"
        case .control: return "⌃"
        case .fn:      return "fn"
        }
    }
}

enum HIDUsageMapper {
    // MARK: - Category

    /// 把 (HID usage page, usage) 映射到一个统计类别。
    /// page 0x07 (Keyboard/Keypad) 走完整映射；page 0x0C (Consumer) 处理 Mac 媒体/音量/亮度键，其余返回 .other 由调用方过滤。
    static func category(usagePage: UInt32, usage: UInt32) -> KeyCategory {
        switch usagePage {
        case UInt32(kHIDPage_KeyboardOrKeypad):
            return keyboardCategory(usage: usage)
        case UInt32(kHIDPage_Consumer):
            return consumerCategory(usage: usage)
        default:
            return .other
        }
    }

    private static func keyboardCategory(usage: UInt32) -> KeyCategory {
        switch usage {
        case 0x04...0x1D:                       return .letter         // A–Z
        case 0x1E...0x27:                       return .digit          // 1–9, 0
        case 0x2A:                              return .backspace
        case 0x2C:                              return .space
        case 0x28, 0x58:                        return .enterKey        // return, keypad enter
        case 0xE0...0xE7:                       return .modifier
        case 0x4F...0x52, 0x4A, 0x4B, 0x4D, 0x4E:
            return .navigation                                          // arrows, home/end/pgup/pgdn
        case 0x3A...0x45, 0x68...0x73:          return .function        // F1–F12, F13–F24
        case 0x59...0x62:                       return .digit           // keypad 1–9, 0(数字小键盘重度用户的 digit 计数曾系统性偏低)
        default:                                return .other
        }
    }

    private static func consumerCategory(usage: UInt32) -> KeyCategory {
        // 我们关心的 Mac 实体 / 虚拟键：音量、亮度、媒体控制、Mission Control 等
        // 全归类为 .function（"功能键"），避免在 schema 里新增 case。
        switch usage {
        case 0xE2,          // Mute
             0xE9, 0xEA,    // Volume Increment / Decrement
             0xB5, 0xB6,    // Scan Next / Previous Track
             0xB7,          // Stop
             0xCD,          // Play/Pause
             0x6F, 0x70,    // Display Brightness Increment / Decrement
             0x6C, 0x6D,    // 部分键盘的亮度键实测走这两个码(HID Usage Tables 里 0x6C 未分配,经验值)
             0xB0, 0xB1, 0xB3, 0xB4: // Play / Pause / Fast Forward / Rewind
            return .function
        default:
            return .other
        }
    }

    // MARK: - KPM 口径辅助（按 page/usage 细分；粗粒度 category 在 .other 里区分不出这些键）

    /// 电源键（Keyboard page，usage 0x66）或 fn/Globe（Apple 顶盖页 0xFF）。Active 口径要排除。
    static func isPowerOrFn(usagePage: UInt32, usage: UInt32) -> Bool {
        if usagePage == UInt32(kHIDPage_KeyboardOrKeypad), usage == 0x66 { return true }  // Power
        if usagePage == 0xFF { return true }   // Apple fn (Globe) — AppleVendorTopCase
        return false
    }

    /// 会在屏幕落字符的符号 / 标点键（Keyboard page，usage 0x2D…0x38 连续区间）：
    /// `- = [ ] \` non-US# `; ' \` `` , . /` —— Effective 口径要计入。
    static func isPrintableSymbol(usagePage: UInt32, usage: UInt32) -> Bool {
        usagePage == UInt32(kHIDPage_KeyboardOrKeypad) && (0x2D...0x38).contains(usage)
    }

    // MARK: - Modifier tracking

    /// 只在 Keyboard 页识别修饰键 — Consumer 页没有修饰键的概念。
    static func modifier(usagePage: UInt32, usage: UInt32) -> Modifier? {
        guard usagePage == UInt32(kHIDPage_KeyboardOrKeypad) else { return nil }
        switch usage {
        case 0xE0, 0xE4: return .control
        case 0xE1, 0xE5: return .shift
        case 0xE2, 0xE6: return .option
        case 0xE3, 0xE7: return .command
        default:         return nil
        }
    }

    // MARK: - Display label

    /// 给修饰键组合卡片用的短标签。只允许返回有限词表，**不能**返回任意字符串
    /// （隐私边界 — `baseKey` 不能成为自由文本字段）。
    static func baseKeyLabel(usagePage: UInt32, usage: UInt32) -> String {
        switch usagePage {
        case UInt32(kHIDPage_KeyboardOrKeypad):
            return keyboardLabel(usage: usage)
        case UInt32(kHIDPage_Consumer):
            return consumerLabel(usage: usage)
        default:
            return String(format: "page0x%X/0x%X", usagePage, usage)
        }
    }

    private static func keyboardLabel(usage: UInt32) -> String {
        switch usage {
        case 0x04...0x1D:
            let letter = Character(UnicodeScalar(UInt8(usage - 0x04 + 0x41)))
            return String(letter)
        case 0x1E...0x26: return String(usage - 0x1E + 1)
        case 0x27: return "0"
        case 0x28: return "↩"
        case 0x29: return "esc"
        case 0x2A: return "⌫"
        case 0x2B: return "⇥"
        case 0x2C: return "␣"
        case 0x2D: return "-"
        case 0x2E: return "="
        case 0x2F: return "["
        case 0x30: return "]"
        case 0x31: return "\\"
        case 0x33: return ";"
        case 0x34: return "'"
        case 0x35: return "`"
        case 0x36: return ","
        case 0x37: return "."
        case 0x38: return "/"
        case 0x39: return "⇪"                       // Caps Lock
        case 0x3A...0x45: return "F\(usage - 0x3A + 1)"  // F1–F12
        case 0x49: return "Ins"
        case 0x4A: return "Home"
        case 0x4B: return "PgUp"
        case 0x4C: return "⌦"                       // Forward delete
        case 0x4D: return "End"
        case 0x4E: return "PgDn"
        case 0x4F: return "→"
        case 0x50: return "←"
        case 0x51: return "↓"
        case 0x52: return "↑"
        // 之前显示成裸 0x.. 的:PrintScreen/ScrollLock/Pause、小键盘区、菜单键、F13–F24。
        case 0x32: return "#"                            // Non-US # / ~
        case 0x46: return "PrtSc"
        case 0x47: return "ScrLk"
        case 0x48: return "Pause"
        case 0x53: return "Num"                          // Keypad NumLock / Clear
        case 0x54: return "K/"
        case 0x55: return "K*"
        case 0x56: return "K-"
        case 0x57: return "K+"
        case 0x58: return "K↩"                           // Keypad Enter
        case 0x59: return "K1"
        case 0x5A: return "K2"
        case 0x5B: return "K3"
        case 0x5C: return "K4"
        case 0x5D: return "K5"
        case 0x5E: return "K6"
        case 0x5F: return "K7"
        case 0x60: return "K8"
        case 0x61: return "K9"
        case 0x62: return "K0"
        case 0x63: return "K."                           // Keypad . / Del
        case 0x65: return "Menu"                         // Application / Menu
        case 0x67: return "K="                           // Keypad =
        case 0x68...0x73: return "F\(usage - 0x68 + 13)" // F13–F24
        // 修饰键 0xE0–0xE7 —— Top keys 里之前显示成裸 0xE? 的就是这些。
        case 0xE0: return "Left ⌃"
        case 0xE1: return "Left ⇧"
        case 0xE2: return "Left ⌥"
        case 0xE3: return "Left ⌘"
        case 0xE4: return "Right ⌃"
        case 0xE5: return "Right ⇧"
        case 0xE6: return "Right ⌥"
        case 0xE7: return "Right ⌘"
        default:   return String(format: "0x%02X", usage)
        }
    }

    private static func consumerLabel(usage: UInt32) -> String {
        switch usage {
        case 0xE2: return "Mute"
        case 0xE9: return "Vol+"
        case 0xEA: return "Vol-"
        case 0xB5: return "Next"
        case 0xB6: return "Prev"
        case 0xB7: return "Stop"
        case 0xCD: return "Play"
        case 0x6F: return "Bright+"
        case 0x70: return "Bright-"
        case 0xB0: return "Play"
        case 0xB1: return "Pause"
        case 0xB3: return "FF"
        case 0xB4: return "Rew"
        default:   return String(format: "csmr0x%X", usage)
        }
    }
}
