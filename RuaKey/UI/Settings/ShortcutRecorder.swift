import SwiftUI
import Carbon.HIToolbox

/// 单个全局快捷键的录制行。整块键帽区都是热区，点击进入录制；录制时**实时**显示当前按住的
/// 键（键帽样式，与 Heatmap 一致）。同一时刻只有一个行能录制——激活别的行会让本行自动结束、
/// 回退到原值。抓到完整组合键即时校验（系统保留 / 重复 / 需修饰符或 F13–F19）。
struct ShortcutRecorder: View {
    @Environment(AppState.self) private var app
    let id: String
    let title: String
    @Binding var spec: HotkeySpec
    var others: [HotkeySpec] = []          // 其它动作的 spec，用于查重
    var showModeToggle: Bool = false
    @Binding var mode: String              // "single" | "triple"
    @Binding var activeID: String?         // 全局唯一：当前正在录制的行 id

    @State private var error: String?
    @State private var liveModifiers: NSEvent.ModifierFlags = []
    @State private var monitor: Any?

    private var recording: Bool { activeID == id }

    /// F13–F19 的虚拟键码（**不连续**，必须用集合，不能用区间）。
    private static let fKeys: Set<UInt16> = [
        UInt16(kVK_F13), UInt16(kVK_F14), UInt16(kVK_F15), UInt16(kVK_F16),
        UInt16(kVK_F17), UInt16(kVK_F18), UInt16(kVK_F19),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                Spacer(minLength: 12)
                if showModeToggle {
                    RKSegmented(selection: $mode, options: [(value: "single", label: String(localized: "Single")),
                                                            (value: "triple", label: String(localized: "Triple-tap"))])
                }
                keycapBox
                Button { error = nil; spec = .empty } label: {
                    RKIcon(name: "xmark.circle.fill", size: 14, color: RKColor.textTertiary)
                }
                .buttonStyle(RKIconPressStyle())
                .accessibilityLabel("Clear")
                .help("Clear")
            }
            if let error {
                HStack { Spacer(); Text(error).font(RKFont.mono(10)).foregroundStyle(RKColor.err) }
                    .padding(.top, 3)
            } else if !recording, !spec.isEmpty, app.hotkeyFailures.contains(id) {
                // 注册失败(典型:组合被别的 app 全局独占)——不再只进 NSLog 静默失效。
                HStack { Spacer(); Text("Not registered. Another app may already use this combo")
                    .font(RKFont.mono(10)).foregroundStyle(RKColor.err) }
                    .padding(.top, 3)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .onChange(of: activeID) { old, new in
            if new == id {
                // 录制期间必须挂起全局热键 —— Carbon 在系统层吞掉已注册组合,本地 NSEvent
                // monitor 根本收不到,否则已绑定的组合既录不进、还会当场触发动作。
                // recordingHotkeys 同时抑制 didSet→applyHotkeys(点别行 Clear 不会把热键注册回来)。
                app.recordingHotkeys = true
                HotkeyManager.shared.unregisterAll()
                startMonitor()
            } else if old == id {
                stopMonitor()
                if new == nil {   // 没有别的行接管录制才恢复注册
                    app.recordingHotkeys = false
                    app.applyHotkeys()
                }
            }
        }
        .onDisappear {
            if recording {
                activeID = nil
                app.recordingHotkeys = false
                app.applyHotkeys()
            }
            stopMonitor()
        }
        // 窗口失焦后本地 NSEvent monitor 收不到按键,录制态会卡在 "Press keys…",而全局
        // 热键已整体挂起——用户切走再切回前热键全失效且无提示。失焦即结束录制
        // (置 nil 走 onChange 路径:停 monitor + 恢复热键注册,等价 onDisappear)。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { activeID = nil }
        }
    }

    // 整块键帽区都是热区 —— 点击切换录制。
    private var keycapBox: some View {
        Button { recording ? (activeID = nil) : (activeID = id) } label: {
            keycaps
                .frame(minWidth: 132, minHeight: 34)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(RKColor.base))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(recording ? RKColor.domKeys : RKColor.border, lineWidth: 1))   // 录制中 = accent(focus 态)
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var keycaps: some View {
        HStack(spacing: 4) {
            if recording {
                let mods = Self.modifierSymbols(liveModifiers)
                if mods.isEmpty {
                    Text("Press keys…").font(RKFont.mono(11)).foregroundStyle(RKColor.domKeys)
                } else {
                    ForEach(Array(mods.enumerated()), id: \.offset) { _, s in keycap(s, hot: false) }
                }
            } else if spec.isEmpty {
                Text("Click to set").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
            } else {
                ForEach(Array(Self.modifierSymbols(NSEvent.ModifierFlags(rawValue: spec.modifiers)).enumerated()),
                        id: \.offset) { _, s in keycap(s, hot: false) }
                keycap(HotkeyManager.keyName(spec.keyCode), hot: true)
            }
        }
    }

    private func keycap(_ label: String, hot: Bool) -> some View {
        let w: CGFloat = label.count <= 1 ? 24 : min(48, 12 + CGFloat(label.count) * 8)
        return RKKeycap(label: label, hot: hot, width: w, height: 24, fontSize: 11)
    }

    // MARK: - 录制

    private func startMonitor() {
        error = nil; liveModifiers = []
        stopMonitor()  // 防御：换行时先撤掉旧的
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { ev in
            if ev.type == .flagsChanged {
                liveModifiers = ev.modifierFlags.intersection([.command, .option, .control, .shift])
            } else {
                handle(ev)
            }
            return nil   // 吞掉，别漏进 UI
        }
    }

    private func stopMonitor() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        liveModifiers = []
    }

    private func handle(_ ev: NSEvent) {
        let mods = ev.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue
        if ev.keyCode == UInt16(kVK_Escape) && mods == 0 { activeID = nil; return }   // Esc 取消录制
        let candidate = HotkeySpec(keyCode: ev.keyCode, modifiers: mods)
        let isFn = Self.fKeys.contains(ev.keyCode)
        // ⇧ 单独不算修饰键 —— 全局注册 ⇧R 会吞掉所有 app 里的大写 R。
        let hasRealMod = !ev.modifierFlags.intersection([.command, .option, .control]).isEmpty
        if !isFn && !hasRealMod { error = String(localized: "Include ⌘, ⌥ or ⌃ (⇧ alone won't work), or use F13–F19"); return }
        if HotkeyManager.isSystemReserved(candidate) { error = String(localized: "Reserved by macOS. Pick another combo"); return }
        if others.contains(candidate) { error = String(localized: "Already used by another RuaKey shortcut"); return }
        // Global bindings are suspended during recording. Reserve before persisting.
        let action: HotkeyAction
        switch id {
        case "listening": action = .toggleListening
        case "hud": action = .toggleHUD
        case "window": action = .showHideWindow
        default: return
        }
        if HotkeyManager.shared.register([action: candidate])[action] == true {
            spec = candidate
            error = nil
        } else {
            error = String(localized: "Shortcut unavailable. Choose another combination.")
        }
        // Reapply the unchanged bindings on failure, including the previous shortcut.
        activeID = nil
    }

    static func modifierSymbols(_ m: NSEvent.ModifierFlags) -> [String] {
        var out: [String] = []
        if m.contains(.control) { out.append("⌃") }
        if m.contains(.option)  { out.append("⌥") }
        if m.contains(.shift)   { out.append("⇧") }
        if m.contains(.command) { out.append("⌘") }
        return out
    }
}
