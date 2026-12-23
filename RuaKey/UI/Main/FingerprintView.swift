import SwiftUI

struct FingerprintView: View {
    @Environment(AppState.self) private var app
    @State private var scheme: FPScheme = .en

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                let fp = app.fingerprint
                let hasHands = fp.finger.leftTotal + fp.finger.rightTotal > 0
                let hasLetters = fp.letterPercent.contains { $0 > 0 }
                let hasCombos = fp.power.comboTotal > 0 || !fp.power.topCombos.isEmpty
                if fp.lifetimeKeystrokes > 0 || fp.category.total > 0 {
                    HStack(alignment: .top, spacing: 16) {
                        if fp.lifetimeKeystrokes > 0 { dnaCard.frame(maxWidth: .infinity) }
                        if fp.category.total > 0 { categoryCard.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if !hasHands && !hasLetters && !hasCombos {
                    ActivityEmptyView(.fingerprint)
                }
                if hasLetters { fingerprintCard }
                if hasHands { handCard }
                if hasCombos { powerCard }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .task { app.refreshFingerprint() }
    }

    // MARK: - Empty state helper

    /// 调用方传入**已含 `// ` 前缀的完整已本地化文案**(让 "// " 前缀留在 key 里)。
    private func emptyState(_ s: String) -> some View {
        Text(s).font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
    }

    /// FPScheme 的展示名映射(显示点本地化;不动 Stats 层的 `FPScheme.label`)。
    private func schemeLabel(_ s: FPScheme) -> String {
        switch s {
        case .en: return String(localized: "English")
        case .qp: return String(localized: "Pinyin")
        case .xh: return String(localized: "Flypy")
        case .ms: return String(localized: "MS")
        case .wb: return String(localized: "Wubi")
        }
    }

    // MARK: - Typing DNA radar(hero)

    /// 六维 Typing DNA 雷达:you(域色面)vs 典型用户(灰虚线)。维度见 `RadarProfile`。
    private var dnaCard: some View {
        let p = app.fingerprint.profile
        let ref = RadarProfile.ref
        let axes = [
            RKRadarAxis(label: String(localized: "SPEED"),     you: p.speed,    ref: ref.speed),
            RKRadarAxis(label: String(localized: "STAMINA"),   you: p.stamina,  ref: ref.stamina),
            RKRadarAxis(label: String(localized: "ACCURACY"),  you: p.accuracy, ref: ref.accuracy),
            RKRadarAxis(label: String(localized: "SHORTCUT"),  you: p.shortcut, ref: ref.shortcut),
            RKRadarAxis(label: String(localized: "NIGHT OWL"), you: p.nightOwl, ref: ref.nightOwl),
            RKRadarAxis(label: String(localized: "BURST"),     you: p.burst,    ref: ref.burst),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Typing DNA"), icon: "hexagon") {
                HStack(spacing: 12) {
                    RKChartLegend(title: Text("you"), icon: "circle.fill", tint: RKColor.domKeys)
                    RKChartLegend(title: Text("typical"), icon: "circle.fill", tint: RKColor.textTertiary)
                }.font(RKFont.mono(9)).foregroundStyle(RKColor.textSecondary)
            }
            if app.fingerprint.lifetimeKeystrokes == 0 {
                emptyState(String(localized: "// not enough typing yet"))
            } else {
                RKRadar(axes: axes, domain: RKColor.domKeys, size: 280)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
        .rkPanel()
    }

    // MARK: - Fingerprint card

    private var fingerprintCard: some View {
        let fp = app.fingerprint
        // rows sorted by the USER's frequency (descending) — stable across toggles
        let order = Array(0..<27).sorted { fp.letterPercent[$0] > fp.letterPercent[$1] }
        let ref = FingerprintReference.distribution(scheme)
        let maxV = max(fp.letterPercent.max() ?? 0.1, ref.max() ?? 0.1, 0.1)
        let m = FingerprintReference.match(userPercent: fp.letterPercent, scheme: scheme)
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Typing fingerprint"), icon: "hand.raised.fingers.spread") {
                Text("≈ \(m)% \(schemeLabel(scheme))")
                    .font(RKFont.mono(11, weight: .semibold)).foregroundStyle(RKColor.domKeys)   // 匹配度是数据读数,非状态
            }
            RKSegmented(selection: $scheme, options: FPScheme.allCases.map { ($0, schemeLabel($0)) })
            if fp.letterPercent.allSatisfy({ $0 == 0 }) {
                emptyState(String(localized: "// no typing data yet"))
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(order.enumerated()), id: \.element) { i, idx in
                        let you = fp.letterPercent[idx]
                        let rf = ref[idx]
                        let rawKey = FingerprintReference.keys[idx]
                        // uppercase only a-z, leave ';' as-is
                        let displayKey = rawKey.count == 1 && rawKey.first?.isLetter == true
                            ? rawKey.uppercased() : rawKey
                        HStack(spacing: 12) {
                            RKKeycap(label: displayKey, width: 30, height: 30, fontSize: 13)
                            ZStack(alignment: .leading) {
                                RKProgressBar(value: maxV > 0 ? you / maxV : 0)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 1).fill(RKColor.textTertiary)
                                        .frame(width: 2, height: 9)
                                        .offset(x: geo.size.width * CGFloat(maxV > 0 ? rf / maxV : 0) - 1, y: -1.5)
                                }
                            }
                            .frame(height: 6)
                            HStack(spacing: 4) {
                                Text(String(format: "%.1f", you)).foregroundStyle(RKColor.amber)        // your value
                                Text("/").foregroundStyle(RKColor.textTertiary)
                                Text(String(format: "%.1f", rf)).foregroundStyle(RKColor.textTertiary)  // reference value
                            }
                            .font(RKFont.mono(11)).frame(minWidth: 76, alignment: .trailing)
                        }
                    }
                }
                HStack(spacing: 14) {
                    RKChartLegend(title: Text("you"), icon: "square.fill", tint: RKColor.amber)
                    RKChartLegend(title: Text("reference"), icon: "minus", tint: RKColor.textTertiary)
                }
                .font(RKFont.mono(10)).foregroundStyle(RKColor.textSecondary)
            }
        }
        .rkPanel()
    }

    // MARK: - Hand load card

    private var handCard: some View {
        let f = app.fingerprint.finger
        let total = f.leftTotal + f.rightTotal
        return VStack(alignment: .leading, spacing: 16) {
            RKPanelHeader(String(localized: "Hand load"), icon: "hand.raised.fingers.spread")
                .help("// per-finger load · thumbs = ⌘ + space (space split 50/50)")
            if total == 0 {
                emptyState(String(localized: "// no data yet"))
            } else {
                HStack(spacing: 36) {
                    RKStatReadout(label: String(localized: "Left"), value: f.leftTotal.formatted(),
                                  tint: RKColor.domKeys, size: RKFont.RKType.d3)
                    RKStatReadout(label: String(localized: "Right"), value: f.rightTotal.formatted(),
                                  tint: RKColor.domKeys, size: RKFont.RKType.d3)
                }
                handSplit(left: Double(f.leftTotal) / Double(total))
                FingerLoadChart(values: f.slots)
            }
        }
        .rkPanel()
    }

    private func handSplit(left: Double) -> some View {
        let percent = Int((left * 100).rounded())
        return VStack(spacing: 8) {
            GeometryReader { geo in
                let split = geo.size.width * left
                ZStack(alignment: .leading) {
                    Rectangle().fill(RKColor.domKeys.opacity(0.45))
                    Rectangle().fill(RKColor.domKeys).frame(width: split)
                    Rectangle().fill(RKColor.base).frame(width: 2).offset(x: split - 1)
                }
                .frame(height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay {
                    Rectangle().fill(RKColor.textPrimary).frame(width: 1.5, height: 38)
                }
            }
            .frame(height: 28)
            HStack {
                Text("LEFT \(percent)%")
                Spacer()
                Text("\(100 - percent)% RIGHT")
            }
            .overlay { Text(verbatim: "50 / 50").accessibilityHidden(true) }
            .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
        }
    }

    // MARK: - Category card

    private var categoryCard: some View {
        let c = app.fingerprint.category
        let rows: [(String, Int)] = [
            (String(localized: "letters"), c.letters), (String(localized: "digits"), c.digits),
            (String(localized: "space"), c.space), (String(localized: "backspaces"), c.backspaces),
            (String(localized: "modifiers"), c.modifiers), (String(localized: "other"), c.other)
        ]
        let maxV = rows.map(\.1).max() ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Category mix"), icon: "chart.bar.fill")
            if c.total == 0 {
                emptyState(String(localized: "// no data yet")).frame(maxHeight: .infinity)
            } else {
                // 首行前 / 各行间 / 末行后都放等量 Spacer → 6 行带相等上下留白均匀铺满卡高,
                // 不再头紧(贴标题)尾松。
                VStack(spacing: 0) {
                    Spacer(minLength: 6)
                    ForEach(rows, id: \.0) { name, v in
                        HStack(spacing: 12) {
                            Text(name).font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary).frame(width: 84, alignment: .leading)
                            RKProgressBar(value: maxV > 0 ? Double(v) / Double(maxV) : 0)
                            Text(v.formatted(.number)).font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary).frame(minWidth: 64, alignment: .trailing)
                        }
                        Spacer(minLength: 6)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        .rkPanel()
    }

    // MARK: - Power-user card

    private var powerCard: some View {
        let p = app.fingerprint.power
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Combo master"), icon: "command")
            if p.topCombos.isEmpty && p.comboTotal == 0 {
                emptyState(String(localized: "// no shortcuts yet"))
            } else {
                RKStatReadout(label: String(localized: "SHORTCUT SHARE"), value: String(format: "%.1f%%", p.shortcutSharePercent), size: 26)
                ForEach(Array(p.topCombos.enumerated()), id: \.element.id) { idx, c in
                    HStack(spacing: 12) {
                        Text("#\(idx + 1)").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                            .frame(width: 26, alignment: .leading)
                        RKCombo(modifiers: c.modifiers, baseKey: normalizedBaseKey(c.baseKey))
                            .frame(minWidth: 140, alignment: .leading)
                        if let trend = p.comboTrends[c.id], (trend.map(\.count).max() ?? 0) > 0 {
                            RKBarSparkline(values: trend.map(\.count), xLabels: trend.map { mmddStr($0.day) }, height: 22)
                                .frame(maxWidth: .infinity)
                        } else { Spacer() }
                        Text(c.count.formatted(.number)).font(RKFont.mono(13)).foregroundStyle(RKColor.textSecondary)
                            .frame(minWidth: 54, alignment: .trailing)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .rkPanel()
    }

    // MARK: - Date formatter helper

    private static let mmdd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM/dd"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()
    private func mmddStr(_ d: Date) -> String { Self.mmdd.string(from: d) }

    /// Map unmapped raw-hex usage codes (e.g. "0x33") back to their punctuation glyph for keycap display.
    private func normalizedBaseKey(_ k: String) -> String {
        let map: [String: String] = ["0x2D": "-", "0x2E": "=", "0x2F": "[", "0x30": "]", "0x31": "\\",
                                     "0x33": ";", "0x34": "'", "0x35": "`", "0x36": ",", "0x37": ".",
                                     "0x38": "/", "0x39": "⇪"]
        return map[k] ?? k
    }
}

private struct FingerLoadChart: View {
    let values: [Int]
    @State private var hover: Int?
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let labels = [String(localized: "Lp"), String(localized: "Lr"), String(localized: "Lm"),
                          String(localized: "Li"), String(localized: "Lt"), String(localized: "Rt"),
                          String(localized: "Ri"), String(localized: "Rm"), String(localized: "Rr"),
                          String(localized: "Rp")]
    private let names = [String(localized: "L Pinky"), String(localized: "L Ring"), String(localized: "L Middle"),
                         String(localized: "L Index"), String(localized: "L Thumb"), String(localized: "R Thumb"),
                         String(localized: "R Index"), String(localized: "R Middle"), String(localized: "R Ring"),
                         String(localized: "R Pinky")]

    var body: some View {
        let peak = values.max() ?? 0
        VStack(alignment: .trailing, spacing: 8) {
            if let index = values.firstIndex(of: peak) {
                Text(verbatim: "\(String(localized: "Peak")) · \(names[index]) · \(peak.formatted())")
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(values.indices, id: \.self) { i in
                    let height = 110 * CGFloat(values[i]) / CGFloat(max(peak, 1))
                    let selected = hover == i
                    VStack(spacing: 8) {
                        ZStack(alignment: .bottom) {
                            if values[i] > 0 {
                                Capsule().fill(RKColor.domKeys.opacity(0.35))
                                    .frame(width: 8, height: height)
                                Circle().fill(RKColor.domKeys)
                                    .frame(width: 12, height: 12)
                                    .offset(y: 6 - height)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 124, alignment: .bottom)
                        .scaleEffect(x: 1, y: appeared || reduceMotion ? 1 : 0, anchor: .bottom)
                        .opacity(hover == nil || selected ? 1 : 0.5)
                        .overlay(alignment: .bottom) {
                            if selected {
                                rkReadoutLabel(values[i].formatted(), coord: names[i])
                                    .fixedSize().offset(y: -height - 12)
                            }
                        }
                        Text(labels[i]).font(RKFont.mono(10))
                            .foregroundStyle(selected ? RKColor.textPrimary : RKColor.textTertiary)
                    }
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hover = i } else if selected { hover = nil }
                    }
                    .zIndex(selected ? 1 : 0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(names[i])
                    .accessibilityValue(values[i].formatted())
                }
            }
            .onAppear { withAnimation(reduceMotion ? nil : RKMotion.grow) { appeared = true } }
        }
    }
}
