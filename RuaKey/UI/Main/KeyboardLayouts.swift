import SwiftUI

/// 物理键盘布局数据(给 Heatmap 页的多布局切换用)。
///
/// 一块布局 = 若干 `KBCluster`。绝大多数布局只有一个簇(rotation 0,键按绝对 u 坐标摆);
/// Alice 用两个 ±9° 旋转的字母簇 + 一个平放的底排簇,做出标志性的人体工学角度。
///
/// 坐标单位是 **u**(1u = 一个标准键宽/键高的步距)。`x/y` 是键左上角(在所属簇的局部坐标系),
/// `w/h` 是键宽高。HID:`page`/`usage` 是主码,`altPage`/`altUsage` 是等价副码(功能行的媒体码)。
/// 热度查表把主码 + 副码的计数相加 —— 所以不管系统怎么 remap 功能行都能亮。

struct KBKey: Identifiable {
    let id = UUID()
    let label: String
    let x: CGFloat
    let y: CGFloat
    var w: CGFloat = 1
    var h: CGFloat = 1
    let page: UInt32
    let usage: UInt32
    var altPage: UInt32? = nil
    var altUsage: UInt32? = nil
    var help: String? = nil
    var resolvedHelp: String { help ?? label }
}

struct KBCluster {
    var keys: [KBKey]             // 局部坐标:键左上角相对簇左上(0,0),u
    var localW: CGFloat          // 簇局部宽(u)
    var localH: CGFloat          // 簇局部高(u)
    var centerX: CGFloat         // 簇中心落在整板的 x(u)
    var centerY: CGFloat         // 簇中心落在整板的 y(u)
    var rotation: Double = 0     // 度数,顺时针为正,**绕簇中心**旋转(位置可精确预测、不会重叠)
}

struct KBLayout: Identifiable {
    let id: String
    let name: String      // 段控短标签
    let boardW: CGFloat   // 整板宽(u)
    let boardH: CGFloat   // 整板高(u)
    let clusters: [KBCluster]
}

// MARK: - 行构造器(让逐键手写紧凑些)

/// 累加式行构造:从 (startX, y) 起,按宽度向右铺键。
private struct RowBuilder {
    var y: CGFloat
    var x: CGFloat
    var keys: [KBKey] = []

    init(_ y: CGFloat, startX: CGFloat = 0) { self.y = y; self.x = startX }

    mutating func add(_ label: String, _ usage: UInt32, _ w: CGFloat = 1, h: CGFloat = 1,
                      page: UInt32 = 0x07, help: String? = nil,
                      altPage: UInt32? = nil, altUsage: UInt32? = nil) {
        keys.append(KBKey(label: label, x: x, y: y, w: w, h: h, page: page, usage: usage,
                          altPage: altPage, altUsage: altUsage, help: help))
        x += w
    }
    mutating func gap(_ g: CGFloat) { x += g }
}

// MARK: - HID usage 速查(page 0x07)

private enum U {
    // 字母
    static let A: UInt32 = 0x04, B: UInt32 = 0x05, C: UInt32 = 0x06, D: UInt32 = 0x07
    static let E: UInt32 = 0x08, F: UInt32 = 0x09, G: UInt32 = 0x0A, H: UInt32 = 0x0B
    static let I: UInt32 = 0x0C, J: UInt32 = 0x0D, K: UInt32 = 0x0E, L: UInt32 = 0x0F
    static let M: UInt32 = 0x10, N: UInt32 = 0x11, O: UInt32 = 0x12, P: UInt32 = 0x13
    static let Q: UInt32 = 0x14, R: UInt32 = 0x15, S: UInt32 = 0x16, T: UInt32 = 0x17
    static let U: UInt32 = 0x18, V: UInt32 = 0x19, W: UInt32 = 0x1A, X: UInt32 = 0x1B
    static let Y: UInt32 = 0x1C, Z: UInt32 = 0x1D
    // 数字
    static let n1: UInt32 = 0x1E, n2: UInt32 = 0x1F, n3: UInt32 = 0x20, n4: UInt32 = 0x21
    static let n5: UInt32 = 0x22, n6: UInt32 = 0x23, n7: UInt32 = 0x24, n8: UInt32 = 0x25
    static let n9: UInt32 = 0x26, n0: UInt32 = 0x27
    // 符号 / 控制
    static let ret: UInt32 = 0x28, esc: UInt32 = 0x29, bksp: UInt32 = 0x2A, tab: UInt32 = 0x2B
    static let space: UInt32 = 0x2C, minus: UInt32 = 0x2D, equal: UInt32 = 0x2E, lbr: UInt32 = 0x2F
    static let rbr: UInt32 = 0x30, bslash: UInt32 = 0x31, semi: UInt32 = 0x33, quote: UInt32 = 0x34
    static let grave: UInt32 = 0x35, comma: UInt32 = 0x36, dot: UInt32 = 0x37, slash: UInt32 = 0x38
    static let caps: UInt32 = 0x39
    // 功能
    static let f1: UInt32 = 0x3A, f2: UInt32 = 0x3B, f3: UInt32 = 0x3C, f4: UInt32 = 0x3D
    static let f5: UInt32 = 0x3E, f6: UInt32 = 0x3F, f7: UInt32 = 0x40, f8: UInt32 = 0x41
    static let f9: UInt32 = 0x42, f10: UInt32 = 0x43, f11: UInt32 = 0x44, f12: UInt32 = 0x45
    // 导航 / 编辑
    static let prtsc: UInt32 = 0x46, scroll: UInt32 = 0x47, pause: UInt32 = 0x48, ins: UInt32 = 0x49
    static let home: UInt32 = 0x4A, pgup: UInt32 = 0x4B, del: UInt32 = 0x4C, end: UInt32 = 0x4D
    static let pgdn: UInt32 = 0x4E, right: UInt32 = 0x4F, left: UInt32 = 0x50, down: UInt32 = 0x51
    static let up: UInt32 = 0x52, menu: UInt32 = 0x65, power: UInt32 = 0x66
    // 修饰
    static let lctl: UInt32 = 0xE0, lsft: UInt32 = 0xE1, lalt: UInt32 = 0xE2, lcmd: UInt32 = 0xE3
    static let rctl: UInt32 = 0xE4, rsft: UInt32 = 0xE5, ralt: UInt32 = 0xE6, rcmd: UInt32 = 0xE7
    // Consumer(媒体)
    static let cPage: UInt32 = 0x0C
}

// MARK: - 布局注册

enum KBLayouts {
    static let defaultID = "macbook"
    static let all: [KBLayout] = [macbook, ansi75, tkl, alice, hhkb]
    static var allIDs: [String] { all.map(\.id) }
    static func layout(_ id: String) -> KBLayout { all.first { $0.id == id } ?? macbook }

    // MARK: - 键位 → 归一化水平位置(HUD 按键方位光影用)

    /// (page, usage) → 键中心在 MacBook 布局上的水平位置 0(最左)…1(最右)。
    /// 给 HUD 边缘光影定方位:A 亮左、P 亮右。含功能行媒体副码。物理布局差异对「方位」
    /// 无关紧要,统一按内置 MacBook 布局查,不随 heatmapLayout 变。查不到返回 nil。
    static func normalizedX(page: UInt32, usage: UInt32) -> Double? {
        normalizedXByCode[posCode(page, usage)]
    }

    private static let normalizedXByCode: [UInt64: Double] = {
        var map: [UInt64: Double] = [:]
        let layout = macbook
        for cluster in layout.clusters {   // macbook 单簇、rotation 0,直接局部→整板平移
            let originX = cluster.centerX - cluster.localW / 2
            for key in cluster.keys {
                let x = Double((originX + key.x + key.w / 2) / layout.boardW)
                map[posCode(key.page, key.usage)] = x
                if let ap = key.altPage, let au = key.altUsage { map[posCode(ap, au)] = x }
            }
        }
        return map
    }()

    private static func posCode(_ page: UInt32, _ usage: UInt32) -> UInt64 {
        (UInt64(page) << 32) | UInt64(usage)
    }

    // MARK: MacBook(内置,功能行带媒体副码)

    static let macbook: KBLayout = {
        var r0 = RowBuilder(0)   // 功能行
        r0.add("esc", U.esc, 1.5, help: "Escape")
        r0.add("F1", U.f1, help: "F1 · Brightness −", altPage: U.cPage, altUsage: 0x70)
        r0.add("F2", U.f2, help: "F2 · Brightness +", altPage: U.cPage, altUsage: 0x6F)
        r0.add("F3", U.f3, help: "F3 · Mission Control")
        r0.add("F4", U.f4, help: "F4 · Spotlight")
        r0.add("F5", U.f5, help: "F5"); r0.add("F6", U.f6, help: "F6")
        r0.add("F7", U.f7, help: "F7 · Previous", altPage: U.cPage, altUsage: 0xB6)
        r0.add("F8", U.f8, help: "F8 · Play/Pause", altPage: U.cPage, altUsage: 0xCD)
        r0.add("F9", U.f9, help: "F9 · Next", altPage: U.cPage, altUsage: 0xB5)
        r0.add("F10", U.f10, help: "F10 · Mute", altPage: U.cPage, altUsage: 0xE2)
        r0.add("F11", U.f11, help: "F11 · Volume −", altPage: U.cPage, altUsage: 0xEA)
        r0.add("F12", U.f12, help: "F12 · Volume +", altPage: U.cPage, altUsage: 0xE9)
        r0.add("⏻", U.power, 1.5, help: "Power")

        var r1 = RowBuilder(1)   // 数字行
        r1.add("`", U.grave); r1.add("1", U.n1); r1.add("2", U.n2); r1.add("3", U.n3)
        r1.add("4", U.n4); r1.add("5", U.n5); r1.add("6", U.n6); r1.add("7", U.n7)
        r1.add("8", U.n8); r1.add("9", U.n9); r1.add("0", U.n0)
        r1.add("-", U.minus); r1.add("=", U.equal); r1.add("⌫", U.bksp, 2, help: "Delete")

        var r2 = RowBuilder(2)   // QWERTY
        r2.add("⇥", U.tab, 1.5, help: "Tab")
        for (l, u) in [("Q", U.Q), ("W", U.W), ("E", U.E), ("R", U.R), ("T", U.T), ("Y", U.Y),
                       ("U", U.U), ("I", U.I), ("O", U.O), ("P", U.P)] { r2.add(l, u) }
        r2.add("[", U.lbr); r2.add("]", U.rbr); r2.add("\\", U.bslash, 1.5)

        var r3 = RowBuilder(3)   // Home row
        r3.add("⇪", U.caps, 1.75, help: "Caps Lock")
        for (l, u) in [("A", U.A), ("S", U.S), ("D", U.D), ("F", U.F), ("G", U.G), ("H", U.H),
                       ("J", U.J), ("K", U.K), ("L", U.L)] { r3.add(l, u) }
        r3.add(";", U.semi); r3.add("'", U.quote); r3.add("↩", U.ret, 2.25, help: "Return")

        var r4 = RowBuilder(4)   // Shift 行
        r4.add("⇧", U.lsft, 2.25, help: "Left Shift")
        for (l, u) in [("Z", U.Z), ("X", U.X), ("C", U.C), ("V", U.V), ("B", U.B), ("N", U.N),
                       ("M", U.M)] { r4.add(l, u) }
        r4.add(",", U.comma); r4.add(".", U.dot); r4.add("/", U.slash)
        r4.add("⇧", U.rsft, 2.75, help: "Right Shift")

        var r5 = RowBuilder(5)   // 底排
        r5.add("fn", 0x00, page: 0xFF, help: "fn (Globe)")
        r5.add("⌃", U.lctl, help: "Control"); r5.add("⌥", U.lalt, help: "Left Option")
        r5.add("⌘", U.lcmd, 1.25, help: "Left Command")
        r5.add("␣", U.space, 5.5, help: "Space")
        r5.add("⌘", U.rcmd, 1.25, help: "Right Command")
        r5.add("⌥", U.ralt, help: "Right Option")
        r5.add("←", U.left, help: "Arrow Left")
        // ↑/↓ 半高叠在一格
        var arrows: [KBKey] = []
        arrows.append(KBKey(label: "↑", x: r5.x, y: 5, w: 1, h: 0.5, page: 0x07, usage: U.up, help: "Arrow Up"))
        arrows.append(KBKey(label: "↓", x: r5.x, y: 5.5, w: 1, h: 0.5, page: 0x07, usage: U.down, help: "Arrow Down"))
        r5.x += 1
        r5.add("→", U.right, help: "Arrow Right")

        let keys = r0.keys + r1.keys + r2.keys + r3.keys + r4.keys + r5.keys + arrows
        return KBLayout(id: "macbook", name: "Mac", boardW: 15, boardH: 6,
                        clusters: [KBCluster(keys: keys, localW: 15, localH: 6, centerX: 7.5, centerY: 3)])
    }()

    // MARK: 75% ANSI

    static let ansi75: KBLayout = {
        var r0 = RowBuilder(0)
        r0.add("esc", U.esc, help: "Escape"); r0.gap(0.25)
        r0.add("F1", U.f1); r0.add("F2", U.f2); r0.add("F3", U.f3); r0.add("F4", U.f4); r0.gap(0.25)
        r0.add("F5", U.f5); r0.add("F6", U.f6); r0.add("F7", U.f7); r0.add("F8", U.f8); r0.gap(0.25)
        r0.add("F9", U.f9); r0.add("F10", U.f10); r0.add("F11", U.f11); r0.add("F12", U.f12); r0.gap(0.25)
        r0.add("⌦", U.del, help: "Forward Delete"); r0.add("home", U.home, help: "Home")

        var r1 = RowBuilder(1)
        r1.add("`", U.grave); r1.add("1", U.n1); r1.add("2", U.n2); r1.add("3", U.n3); r1.add("4", U.n4)
        r1.add("5", U.n5); r1.add("6", U.n6); r1.add("7", U.n7); r1.add("8", U.n8); r1.add("9", U.n9)
        r1.add("0", U.n0); r1.add("-", U.minus); r1.add("=", U.equal); r1.add("⌫", U.bksp, 2, help: "Backspace")
        r1.add("⇞", U.pgup, help: "Page Up")

        var r2 = RowBuilder(2)
        r2.add("⇥", U.tab, 1.5, help: "Tab")
        for (l, u) in [("Q", U.Q), ("W", U.W), ("E", U.E), ("R", U.R), ("T", U.T), ("Y", U.Y),
                       ("U", U.U), ("I", U.I), ("O", U.O), ("P", U.P)] { r2.add(l, u) }
        r2.add("[", U.lbr); r2.add("]", U.rbr); r2.add("\\", U.bslash, 1.5)
        r2.add("⇟", U.pgdn, help: "Page Down")

        var r3 = RowBuilder(3)
        r3.add("⇪", U.caps, 1.75, help: "Caps Lock")
        for (l, u) in [("A", U.A), ("S", U.S), ("D", U.D), ("F", U.F), ("G", U.G), ("H", U.H),
                       ("J", U.J), ("K", U.K), ("L", U.L)] { r3.add(l, u) }
        r3.add(";", U.semi); r3.add("'", U.quote); r3.add("↩", U.ret, 2.25, help: "Return")
        r3.add("⌦", U.del, help: "Forward Delete")

        var r4 = RowBuilder(4)
        r4.add("⇧", U.lsft, 2.25, help: "Left Shift")
        for (l, u) in [("Z", U.Z), ("X", U.X), ("C", U.C), ("V", U.V), ("B", U.B), ("N", U.N),
                       ("M", U.M)] { r4.add(l, u) }
        r4.add(",", U.comma); r4.add(".", U.dot); r4.add("/", U.slash)
        r4.add("⇧", U.rsft, 1.75, help: "Right Shift")
        r4.add("↑", U.up, help: "Arrow Up"); r4.add("end", U.end, help: "End")

        var r5 = RowBuilder(5)
        r5.add("⌃", U.lctl, 1.25, help: "Control"); r5.add("⌘", U.lcmd, 1.25, help: "Command")
        r5.add("⌥", U.lalt, 1.25, help: "Option")
        r5.add("␣", U.space, 6.25, help: "Space")
        r5.add("⌥", U.ralt, help: "Right Option"); r5.add("fn", 0x00, page: 0xFF, help: "Fn")
        r5.add("⌃", U.rctl, help: "Right Control")
        r5.add("←", U.left, help: "Arrow Left"); r5.add("↓", U.down, help: "Arrow Down")
        r5.add("→", U.right, help: "Arrow Right")

        let keys = r0.keys + r1.keys + r2.keys + r3.keys + r4.keys + r5.keys
        return KBLayout(id: "ansi75", name: "75%", boardW: 16, boardH: 6,
                        clusters: [KBCluster(keys: keys, localW: 16, localH: 6, centerX: 8, centerY: 3)])
    }()

    // MARK: 80% TKL ANSI

    static let tkl: KBLayout = {
        var r0 = RowBuilder(0)
        r0.add("esc", U.esc, help: "Escape"); r0.gap(1)
        r0.add("F1", U.f1); r0.add("F2", U.f2); r0.add("F3", U.f3); r0.add("F4", U.f4); r0.gap(0.5)
        r0.add("F5", U.f5); r0.add("F6", U.f6); r0.add("F7", U.f7); r0.add("F8", U.f8); r0.gap(0.5)
        r0.add("F9", U.f9); r0.add("F10", U.f10); r0.add("F11", U.f11); r0.add("F12", U.f12); r0.gap(0.25)
        r0.add("PrtSc", U.prtsc, help: "Print Screen"); r0.add("Scrl", U.scroll, help: "Scroll Lock")
        r0.add("Pause", U.pause, help: "Pause")

        var r1 = RowBuilder(1)
        r1.add("`", U.grave); r1.add("1", U.n1); r1.add("2", U.n2); r1.add("3", U.n3); r1.add("4", U.n4)
        r1.add("5", U.n5); r1.add("6", U.n6); r1.add("7", U.n7); r1.add("8", U.n8); r1.add("9", U.n9)
        r1.add("0", U.n0); r1.add("-", U.minus); r1.add("=", U.equal); r1.add("⌫", U.bksp, 2, help: "Backspace")
        r1.gap(0.25)
        r1.add("ins", U.ins, help: "Insert"); r1.add("home", U.home, help: "Home"); r1.add("⇞", U.pgup, help: "Page Up")

        var r2 = RowBuilder(2)
        r2.add("⇥", U.tab, 1.5, help: "Tab")
        for (l, u) in [("Q", U.Q), ("W", U.W), ("E", U.E), ("R", U.R), ("T", U.T), ("Y", U.Y),
                       ("U", U.U), ("I", U.I), ("O", U.O), ("P", U.P)] { r2.add(l, u) }
        r2.add("[", U.lbr); r2.add("]", U.rbr); r2.add("\\", U.bslash, 1.5)
        r2.gap(0.25)
        r2.add("⌦", U.del, help: "Forward Delete"); r2.add("end", U.end, help: "End"); r2.add("⇟", U.pgdn, help: "Page Down")

        var r3 = RowBuilder(3)
        r3.add("⇪", U.caps, 1.75, help: "Caps Lock")
        for (l, u) in [("A", U.A), ("S", U.S), ("D", U.D), ("F", U.F), ("G", U.G), ("H", U.H),
                       ("J", U.J), ("K", U.K), ("L", U.L)] { r3.add(l, u) }
        r3.add(";", U.semi); r3.add("'", U.quote); r3.add("↩", U.ret, 2.25, help: "Return")

        var r4 = RowBuilder(4)
        r4.add("⇧", U.lsft, 2.25, help: "Left Shift")
        for (l, u) in [("Z", U.Z), ("X", U.X), ("C", U.C), ("V", U.V), ("B", U.B), ("N", U.N),
                       ("M", U.M)] { r4.add(l, u) }
        r4.add(",", U.comma); r4.add(".", U.dot); r4.add("/", U.slash)
        r4.add("⇧", U.rsft, 2.75, help: "Right Shift")
        r4.gap(1.25)
        r4.add("↑", U.up, help: "Arrow Up")

        var r5 = RowBuilder(5)
        r5.add("⌃", U.lctl, 1.25, help: "Control"); r5.add("⌘", U.lcmd, 1.25, help: "Command")
        r5.add("⌥", U.lalt, 1.25, help: "Option")
        r5.add("␣", U.space, 6.25, help: "Space")
        r5.add("⌥", U.ralt, 1.25, help: "Right Option"); r5.add("⌘", U.rcmd, 1.25, help: "Right Command")
        r5.add("☰", U.menu, 1.25, help: "Menu"); r5.add("⌃", U.rctl, 1.25, help: "Right Control")
        r5.gap(0.25)
        r5.add("←", U.left, help: "Arrow Left"); r5.add("↓", U.down, help: "Arrow Down")
        r5.add("→", U.right, help: "Arrow Right")

        let keys = r0.keys + r1.keys + r2.keys + r3.keys + r4.keys + r5.keys
        return KBLayout(id: "tkl", name: "TKL", boardW: 18.25, boardH: 6,
                        clusters: [KBCluster(keys: keys, localW: 18.25, localH: 6, centerX: 9.125, centerY: 3)])
    }()

    // MARK: Alice(分体人体工学,两半 ±9°)

    static let alice: KBLayout = {
        // 左半(含底排修饰/空格):整簇绕中心 **逆时针 −10°** —— 内缘(右,靠中)抬高、外缘
        // (左)压低,字母行向中心爬升,做出 Alice 左翼。底排跟着一起转。
        var l0 = RowBuilder(0)
        l0.add("esc", U.esc, help: "Escape")
        for (s, u) in [("1", U.n1), ("2", U.n2), ("3", U.n3), ("4", U.n4), ("5", U.n5), ("6", U.n6)] { l0.add(s, u) }
        var l1 = RowBuilder(1)
        l1.add("⇥", U.tab, 1.5, help: "Tab")
        for (s, u) in [("Q", U.Q), ("W", U.W), ("E", U.E), ("R", U.R), ("T", U.T)] { l1.add(s, u) }
        var l2 = RowBuilder(2)
        l2.add("⇪", U.caps, 1.75, help: "Caps Lock")
        for (s, u) in [("A", U.A), ("S", U.S), ("D", U.D), ("F", U.F), ("G", U.G)] { l2.add(s, u) }
        var l3 = RowBuilder(3)
        l3.add("⇧", U.lsft, 2.25, help: "Left Shift")
        for (s, u) in [("Z", U.Z), ("X", U.X), ("C", U.C), ("V", U.V), ("B", U.B)] { l3.add(s, u) }
        var l4 = RowBuilder(4)
        l4.add("⌥", U.lalt, 1.5, help: "Left Option"); l4.add("⌃", U.lctl, 1.5, help: "Control")
        l4.add("␣", U.space, 2, help: "Space"); l4.add("⌘", U.lcmd, help: "Command")
        let leftKeys = l0.keys + l1.keys + l2.keys + l3.keys + l4.keys
        let leftCluster = KBCluster(keys: leftKeys, localW: 7.25, localH: 5,
                                    centerX: 4.1, centerY: 3.2, rotation: -10)

        // 右半(含底排空格/修饰):整簇绕中心 **顺时针 +10°** —— 内缘(左,靠中)抬高。
        var r0 = RowBuilder(0)
        for (s, u) in [("7", U.n7), ("8", U.n8), ("9", U.n9), ("0", U.n0), ("-", U.minus), ("=", U.equal)] { r0.add(s, u) }
        r0.add("⌫", U.bksp, 2, help: "Backspace")
        var r1 = RowBuilder(1)
        for (s, u) in [("Y", U.Y), ("U", U.U), ("I", U.I), ("O", U.O), ("P", U.P)] { r1.add(s, u) }
        r1.add("[", U.lbr); r1.add("]", U.rbr); r1.add("\\", U.bslash, 1.5)
        var r2 = RowBuilder(2)
        for (s, u) in [("H", U.H), ("J", U.J), ("K", U.K), ("L", U.L)] { r2.add(s, u) }
        r2.add(";", U.semi); r2.add("'", U.quote); r2.add("↩", U.ret, 2.25, help: "Return")
        var r3 = RowBuilder(3)
        for (s, u) in [("N", U.N), ("M", U.M)] { r3.add(s, u) }
        r3.add(",", U.comma); r3.add(".", U.dot); r3.add("/", U.slash)
        r3.add("⇧", U.rsft, 1.75, help: "Right Shift")
        var r4 = RowBuilder(4)
        r4.add("␣", U.space, 2.75, help: "Space"); r4.add("⌃", U.rctl, 1.5, help: "Right Control")
        let rightKeys = r0.keys + r1.keys + r2.keys + r3.keys + r4.keys
        let rightCluster = KBCluster(keys: rightKeys, localW: 8.5, localH: 5,
                                     centerX: 13.0, centerY: 3.2, rotation: 10)

        // 方向键(平放,倒 T,贴右下角)
        var a = RowBuilder(0)
        a.x = 1; a.add("↑", U.up, help: "Up")
        var a2 = RowBuilder(1)
        a2.add("←", U.left, help: "Left"); a2.add("↓", U.down, help: "Down"); a2.add("→", U.right, help: "Right")
        let arrowCluster = KBCluster(keys: a.keys + a2.keys, localW: 3, localH: 2,
                                     centerX: 18.3, centerY: 5.3)

        return KBLayout(id: "alice", name: "Alice", boardW: 20, boardH: 6.9,
                        clusters: [leftCluster, rightCluster, arrowCluster])
    }()

    // MARK: HHKB 60%(QMK 60_hhkb 权威几何)

    static let hhkb: KBLayout = {
        var r0 = RowBuilder(0)   // Esc 1..0 - = \ `(grave) —— 退格挪到下一行
        r0.add("esc", U.esc, help: "Escape")
        for (s, u) in [("1", U.n1), ("2", U.n2), ("3", U.n3), ("4", U.n4), ("5", U.n5),
                       ("6", U.n6), ("7", U.n7), ("8", U.n8), ("9", U.n9), ("0", U.n0)] { r0.add(s, u) }
        r0.add("-", U.minus); r0.add("=", U.equal); r0.add("\\", U.bslash); r0.add("`", U.grave)

        var r1 = RowBuilder(1)   // Tab Q..] Backspace(1.5,行尾)—— HHKB 标志
        r1.add("⇥", U.tab, 1.5, help: "Tab")
        for (s, u) in [("Q", U.Q), ("W", U.W), ("E", U.E), ("R", U.R), ("T", U.T), ("Y", U.Y),
                       ("U", U.U), ("I", U.I), ("O", U.O), ("P", U.P)] { r1.add(s, u) }
        r1.add("[", U.lbr); r1.add("]", U.rbr); r1.add("⌫", U.bksp, 1.5, help: "Delete (Backspace)")

        var r2 = RowBuilder(2)   // Control(Caps 位)A..' Enter
        r2.add("⌃", U.lctl, 1.75, help: "Control")
        for (s, u) in [("A", U.A), ("S", U.S), ("D", U.D), ("F", U.F), ("G", U.G), ("H", U.H),
                       ("J", U.J), ("K", U.K), ("L", U.L)] { r2.add(s, u) }
        r2.add(";", U.semi); r2.add("'", U.quote); r2.add("↩", U.ret, 2.25, help: "Return")

        var r3 = RowBuilder(3)   // Shift Z../ RShift(1.75) Fn(独立 1u)
        r3.add("⇧", U.lsft, 2.25, help: "Left Shift")
        for (s, u) in [("Z", U.Z), ("X", U.X), ("C", U.C), ("V", U.V), ("B", U.B), ("N", U.N),
                       ("M", U.M)] { r3.add(s, u) }
        r3.add(",", U.comma); r3.add(".", U.dot); r3.add("/", U.slash)
        r3.add("⇧", U.rsft, 1.75, help: "Right Shift")
        r3.add("fn", 0x00, page: 0xFF, help: "Fn")

        var r4 = RowBuilder(4, startX: 1.5)   // 内缩底排:⌥ ⌘ ␣(7) ⌘ ⌥
        r4.add("⌥", U.lalt, help: "Left Option"); r4.add("⌘", U.lcmd, 1.5, help: "Left Command")
        r4.add("␣", U.space, 7, help: "Space")
        r4.add("⌘", U.rcmd, 1.5, help: "Right Command"); r4.add("⌥", U.ralt, help: "Right Option")

        let keys = r0.keys + r1.keys + r2.keys + r3.keys + r4.keys
        return KBLayout(id: "hhkb", name: "HHKB", boardW: 15, boardH: 5,
                        clusters: [KBCluster(keys: keys, localW: 15, localH: 5, centerX: 7.5, centerY: 2.5)])
    }()
}
