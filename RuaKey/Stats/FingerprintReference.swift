// Aggregate 27-key reference distributions for the typing fingerprint.
// Sources include Jun Da's toneless syllable frequencies and the RIME
// double_pinyin_mspy and wubi86 layouts. Each row totals approximately 100%.

enum FPScheme: String, CaseIterable, Identifiable, Sendable {
    case en, qp, xh, ms, wb
    var id: String { rawValue }
    var label: String {
        switch self {
        case .en: return "English"
        case .qp: return "Pinyin"
        case .xh: return "Flypy"
        case .ms: return "MS"
        case .wb: return "Wubi"
        }
    }
}

enum FingerprintReference {
    static let keys: [String] = (0..<26).map { String(UnicodeScalar(0x61 + $0)!) } + [";"]

    static let en: [Double] = [8.1684, 1.4897, 2.7794, 4.2492, 12.6975, 2.2296, 2.0196, 6.0888, 6.9686, 0.1500, 0.7698, 4.0292, 2.4095, 6.7487, 7.5085, 1.9296, 0.1000, 5.9888, 6.3287, 9.0582, 2.7594, 0.9798, 2.3595, 0.1500, 1.9696, 0.0700, 0.0000]
    static let qp: [Double] = [9.8711, 1.4851, 1.3199, 3.5931, 7.9411, 0.8501, 6.6864, 7.1254, 13.7213, 2.2514, 0.6344, 1.8079, 1.1477, 11.5251, 5.6160, 0.3770, 1.0595, 1.0375, 3.1363, 1.2955, 7.8194, 0.0918, 1.2672, 1.7676, 3.1700, 3.4021, 0.0000]
    static let xh: [Double] = [2.3734, 3.2083, 2.3142, 7.2645, 6.0060, 3.2984, 3.6195, 3.7837, 9.8383, 5.2255, 2.8178, 3.7304, 3.4405, 2.0000, 2.3522, 1.2345, 2.0867, 2.5699, 2.7801, 2.4053, 8.0517, 4.3158, 3.2054, 3.3402, 5.2378, 3.4996, 0.0000]
    static let ms: [Double] = [2.3734, 3.9068, 1.3239, 6.3886, 6.0060, 3.2984, 3.6195, 3.7837, 9.8383, 5.2255, 2.6357, 4.6063, 3.4405, 2.2962, 2.3522, 1.0791, 2.0867, 2.5699, 2.7801, 2.4053, 8.0517, 4.3158, 2.5951, 3.3051, 4.8101, 3.1226, 1.7833]
    static let wb: [Double] = [2.5296, 2.5226, 2.8070, 4.6564, 3.0444, 6.3617, 9.1434, 6.1599, 4.2993, 3.9911, 5.0175, 2.1745, 2.9618, 4.8907, 1.1143, 2.5702, 4.2364, 2.9726, 2.1468, 5.8637, 4.7574, 2.1795, 4.6934, 2.1618, 6.7438, 0.0000, 0.0000]

    static func distribution(_ s: FPScheme) -> [Double] {
        switch s { case .en: return en; case .qp: return qp; case .xh: return xh; case .ms: return ms; case .wb: return wb }
    }

    /// HID keyboard-page (0x07) usage → finger slot. 0..4 = L pinky,ring,middle,index,thumb; 5..9 = R thumb,index,middle,ring,pinky.
    /// Standard QWERTY touch-typing assignment over letters, digits, punctuation, and modifier/edit keys.
    /// EXCLUDED here (handled explicitly in fingerprintStats to avoid double-counting): space 0x2C (split 50/50
    /// across both thumbs) and ⌘ 0xE3/0xE7 (L/R thumb). fn is not capturable.
    static let fingerSlot: [Int: Int] = [
        // letters
        0x04:0, 0x14:0, 0x1D:0,                          // A Q Z       → L pinky
        0x1A:1, 0x16:1, 0x1B:1,                          // W S X       → L ring
        0x08:2, 0x07:2, 0x06:2,                          // E D C       → L middle
        0x15:3, 0x17:3, 0x09:3, 0x0A:3, 0x19:3, 0x05:3,  // R T F G V B → L index
        0x1C:6, 0x18:6, 0x0B:6, 0x0D:6, 0x11:6, 0x10:6,  // Y U H J N M → R index
        0x0C:7, 0x0E:7,                                  // I K         → R middle
        0x12:8, 0x0F:8,                                  // O L         → R ring
        0x13:9,                                          // P           → R pinky
        // digits
        0x1E:0, 0x1F:1, 0x20:2, 0x21:3, 0x22:3,          // 1 2 3 4 5   → L
        0x23:6, 0x24:6, 0x25:7, 0x26:8, 0x27:9,          // 6 7 8 9 0   → R
        // punctuation
        0x36:7, 0x37:8,                                  // , .         → R middle / ring
        0x35:0,                                          // `           → L pinky
        0x33:9, 0x34:9, 0x2D:9, 0x2E:9, 0x2F:9, 0x30:9,  // ; ' - = [ ] → R pinky
        0x31:9, 0x38:9, 0x28:9, 0x2A:9,                  // \ / Return Backspace → R pinky
        // edit / modifier keys (space + ⌘ handled explicitly elsewhere)
        0x2B:0, 0x39:0, 0x29:0,                          // Tab CapsLock Esc → L pinky
        0xE0:0, 0xE1:0, 0xE2:4,                          // L-Ctrl L-Shift → L pinky; L-Alt → L thumb
        0xE4:9, 0xE5:9, 0xE6:5,                          // R-Ctrl R-Shift → R pinky; R-Alt → R thumb
    ]

    static func match(userPercent: [Double], scheme: FPScheme) -> Int {
        let ref = distribution(scheme); let ks = keys.count
        guard userPercent.count == ks, ref.count == ks else { return 0 }
        let mu = userPercent.reduce(0,+)/Double(ks), mr = ref.reduce(0,+)/Double(ks)
        var d = 0.0, na = 0.0, nb = 0.0
        for i in 0..<ks { let x = userPercent[i]-mu, y = ref[i]-mr; d += x*y; na += x*x; nb += y*y }
        guard na > 0, nb > 0 else { return 0 }
        return max(0, Int((d/(na*nb).squareRoot()*100).rounded()))
    }
}
