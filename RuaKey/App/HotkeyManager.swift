import AppKit
import Carbon.HIToolbox

/// 一个全局组合键：NSEvent 虚拟键码 + NSEvent 修饰符（device-independent 子集）。
/// 用 NSEvent 体系存储（录制时直接拿 `NSEvent.keyCode` / `modifierFlags`），注册时转 Carbon。
struct HotkeySpec: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt          // NSEvent.ModifierFlags.rawValue（.command/.shift/.option/.control）

    static let empty = HotkeySpec(keyCode: 0, modifiers: 0)
    var isEmpty: Bool { keyCode == 0 && modifiers == 0 }

    /// 仅取我们关心的四个修饰符，过滤掉 capsLock / function / numericPad 等。
    var cleanModifiers: UInt {
        modifiers & NSEvent.ModifierFlags([.command, .shift, .option, .control]).rawValue
    }

    /// 人类可读，如 "⌘⇧R" / "F13"。
    var display: String {
        guard !isEmpty else { return "—" }
        var s = ""
        let m = NSEvent.ModifierFlags(rawValue: modifiers)
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option)  { s += "⌥" }
        if m.contains(.shift)   { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        return s + HotkeyManager.keyName(keyCode)
    }

    /// 转 Carbon 修饰符位。
    var carbonModifiers: UInt32 {
        let m = NSEvent.ModifierFlags(rawValue: modifiers)
        var c: UInt32 = 0
        if m.contains(.command) { c |= UInt32(cmdKey) }
        if m.contains(.shift)   { c |= UInt32(shiftKey) }
        if m.contains(.option)  { c |= UInt32(optionKey) }
        if m.contains(.control) { c |= UInt32(controlKey) }
        return c
    }
}

enum HotkeyAction: Int { case toggleListening = 1, toggleHUD = 2, showHideWindow = 3 }

/// 全局热键注册（Carbon `RegisterEventHotKey`）。选 Carbon 而非 NSEvent 全局监听：
/// 无需辅助功能 / 额外权限、原生支持 F13–F19、且会吃掉组合键不漏给别的 app。
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    private var registered: [HotkeyAction: HotkeySpec] = [:]
    private var handler: EventHandlerRef?
    /// 触发回调：由 AppState 注入。
    var onFire: ((HotkeyAction) -> Void)?

    private init() { installHandler() }

    // MARK: - 系统保留键检测

    /// 系统保留组合检测。Carbon 对系统级组合常「注册成功但永不触发」，无法靠返回码识别，
    /// 所以注册前主动拦：① `CopySymbolicHotKeys` 查**当前实际启用**的系统快捷键（跟随用户在
    /// 系统设置里的改键/停用，Spotlight 挪到 ⌥Space 也拦得住）；② 一小张惯例表兜底——
    /// ⌘Q/⌘W/⌘H/⌘M/⌘Tab 这类不在 symbolic hotkeys 里、但抢了会坏所有 app 的菜单惯例键。
    nonisolated static func isSystemReserved(_ spec: HotkeySpec) -> Bool {
        if conventionReserved(spec) { return true }
        if let live = enabledSymbolicHotkeys() {
            let mask = UInt32(cmdKey | shiftKey | optionKey | controlKey)
            return live.contains { $0.code == UInt32(spec.keyCode) && $0.mods & mask == spec.carbonModifiers }
        }
        return staticReserved(spec)   // API 失败才退回完整静态表
    }

    /// 当前系统里**启用中**的 symbolic hotkeys（Spotlight / 截图 / Mission Control / 输入法…）。
    /// API 失败返回 nil（由调用方退静态表）。
    nonisolated private static func enabledSymbolicHotkeys() -> [(code: UInt32, mods: UInt32)]? {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return list.compactMap { item in
            guard (item[kHISymbolicHotKeyEnabled] as? Bool) == true,
                  let code = item[kHISymbolicHotKeyCode] as? Int, code >= 0, code <= UInt16.max,
                  let mods = item[kHISymbolicHotKeyModifiers] as? Int else { return nil }
            return (UInt32(code), UInt32(truncatingIfNeeded: mods))
        }
    }

    /// 菜单/系统惯例键 —— 不出现在 symbolic hotkeys 里，但全局抢走会坏所有 app。
    nonisolated private static func conventionReserved(_ spec: HotkeySpec) -> Bool {
        let cmd = NSEvent.ModifierFlags.command.rawValue
        let sft = NSEvent.ModifierFlags.shift.rawValue
        let opt = NSEvent.ModifierFlags.option.rawValue
        let conventions: [(UInt16, UInt)] = [
            (UInt16(kVK_Tab),    cmd),         // ⌘Tab 切应用
            (UInt16(kVK_Tab),    cmd | sft),   // ⌘⇧Tab
            (UInt16(kVK_Escape), cmd | opt),   // ⌘⌥Esc 强制退出
            (UInt16(kVK_ANSI_Q), cmd),         // ⌘Q
            (UInt16(kVK_ANSI_W), cmd),         // ⌘W
            (UInt16(kVK_ANSI_H), cmd),         // ⌘H
            (UInt16(kVK_ANSI_M), cmd),         // ⌘M
        ]
        return conventions.contains { $0.0 == spec.keyCode && $0.1 == spec.cleanModifiers }
    }

    /// 静态兜底表（仅当 CopySymbolicHotKeys 不可用时）：常见默认绑定。
    nonisolated private static func staticReserved(_ spec: HotkeySpec) -> Bool {
        let cmd = NSEvent.ModifierFlags.command.rawValue
        let ctl = NSEvent.ModifierFlags.control.rawValue
        let sft = NSEvent.ModifierFlags.shift.rawValue
        let reserved: [(UInt16, UInt)] = [
            (UInt16(kVK_Space), cmd),          // Spotlight ⌘Space
            (UInt16(kVK_Space), ctl),          // 切输入法 ⌃Space
            (UInt16(kVK_ANSI_3), cmd | sft),   // 截图整屏
            (UInt16(kVK_ANSI_4), cmd | sft),   // 截图选区
            (UInt16(kVK_ANSI_5), cmd | sft),   // 截图工具
            (UInt16(kVK_UpArrow),    ctl),     // Mission Control
            (UInt16(kVK_DownArrow),  ctl),     // App Exposé
            (UInt16(kVK_LeftArrow),  ctl),     // 切桌面
            (UInt16(kVK_RightArrow), ctl),
        ]
        return reserved.contains { $0.0 == spec.keyCode && $0.1 == spec.cleanModifiers }
    }

    // MARK: - 注册

    /// 注册全部动作；空的跳过。返回每个动作是否注册成功（false = RegisterEventHotKey 报错）。
    @discardableResult
    func register(_ specs: [HotkeyAction: HotkeySpec]) -> [HotkeyAction: Bool] {
        // Keep a successfully reserved combination through the recorder's commit.
        for action in Array(refs.keys) where registered[action] != specs[action] {
            if let ref = refs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
            registered[action] = nil
        }
        var ok: [HotkeyAction: Bool] = [:]
        for (action, spec) in specs where !spec.isEmpty {
            if registered[action] == spec {
                ok[action] = true
                continue
            }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x52554159), id: UInt32(action.rawValue)) // 'RUAY'
            let status = RegisterEventHotKey(UInt32(spec.keyCode), spec.carbonModifiers, id,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action] = ref; registered[action] = spec; ok[action] = true
            } else {
                ok[action] = false
            }
        }
        return ok
    }

    func unregisterAll() {
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        registered.removeAll()
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return noErr }
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let action = HotkeyAction(rawValue: Int(hkID.id))
            DispatchQueue.main.async { if let action { mgr.onFire?(action) } }
            return noErr
        }, 1, &spec, ptr, &handler)
    }

    // MARK: - 键名翻译

    /// 虚拟键码 → 显示名（字母数字用当前布局翻译；F1–F19 与常见特殊键查表）。
    nonisolated static func keyName(_ code: UInt16) -> String {
        let map: [UInt16: String] = [
            UInt16(kVK_F1): "F1",   UInt16(kVK_F2): "F2",   UInt16(kVK_F3): "F3",   UInt16(kVK_F4): "F4",
            UInt16(kVK_F5): "F5",   UInt16(kVK_F6): "F6",   UInt16(kVK_F7): "F7",   UInt16(kVK_F8): "F8",
            UInt16(kVK_F9): "F9",   UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
            UInt16(kVK_F13): "F13", UInt16(kVK_F14): "F14", UInt16(kVK_F15): "F15", UInt16(kVK_F16): "F16",
            UInt16(kVK_F17): "F17", UInt16(kVK_F18): "F18", UInt16(kVK_F19): "F19",
            UInt16(kVK_Space): "Space", UInt16(kVK_Return): "↩", UInt16(kVK_Escape): "⎋",
            UInt16(kVK_Tab): "⇥", UInt16(kVK_Delete): "⌫",
            UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
            UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
        ]
        if let s = map[code] { return s }
        if let s = layoutChar(code) { return s.uppercased() }
        return "key\(code)"
    }

    nonisolated private static func layoutChar(_ code: UInt16) -> String? {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let r = data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            return UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeys, chars.count, &len, &chars)
        }
        guard r == noErr, len > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: len)
    }
}
