import SwiftUI

/// 鼠标悬停在某个键帽上时,上抛给页面读数行的数据。`cellID` 用 KBKey 的 UUID(布局是
/// `KBLayouts` 的 static let,会话内稳定),做离开时的 id 守卫,避免键间滑动闪烁。
/// ⚠️ 不能用 `page<<32|usage` 当守卫:Alice 布局左右两半各有一个空格,usage 相同——
/// 从一半空格滑到另一半时,前者的 exit 会把后者刚设置的 hover 误清掉,读数行闪空。
/// 占比由页面用其 `totalPresses` 现算(读数行那头才有总数),这里只报键名 + 次数。
struct HeatHoverInfo: Equatable {
    let cellID: UUID
    let name: String
    let count: Int
}

/// 按键热力图渲染器 —— 吃一个 `KBLayout`(MacBook / 75% / TKL / Alice / HHKB,见
/// `KeyboardLayouts.swift`)+ per-key 计数,画出整块键盘。每个键帽:
///  - 底色走 `RKColor.ramp(domKeys,·)` 域色明度梯度,强度 = log(count+1)/log(max+1)(对数压长尾,
///    低频键被显著提亮、彼此拉开);从未按过的键(count==0)用 `noData` 灰格,画出整块键盘轮廓。
///  - 叠一层光泽渐变 + 顶部高光线,做出机械键帽凸起质感;最热端发一圈克制的 domKeys 辉光。
///  - 字面用 SF Mono;悬停经 `.onHover` 上抛 `hovered`,由页面的固定读数行展示。
///
/// 布局是「簇」的集合:多数布局单簇(绝对坐标);Alice 用两个 ±9° 旋转的字母簇 + 平放底排。
/// 功能键同时计入 Keyboard page(0x07)主码与 Consumer page(0x0C)媒体副码,两者计数相加。
struct KeyboardHeatmapView: View {
    let counts: [KeyCount]
    let layout: KBLayout
    @Binding var hovered: HeatHoverInfo?

    private static let radius: CGFloat = 5

    /// ⚠️ 计算属性,**每次访问都完整重建字典**——整板渲染要查 ~200 次,必须在 body 里取一次
    /// 存进局部变量传下去,别在 per-key 路径上反复访问(曾经如此,一次 body 求值 200+ 次建表)。
    private var lookup: [UInt64: Int] {
        Dictionary(counts.map { ($0.id, $0.count) }, uniquingKeysWith: +)
    }

    private func count(_ k: KBKey, in table: [UInt64: Int]) -> Int {
        let primary = table[(UInt64(k.page) << 32) | UInt64(k.usage)] ?? 0
        let alt: Int = {
            guard let ap = k.altPage, let au = k.altUsage else { return 0 }
            return table[(UInt64(ap) << 32) | UInt64(au)] ?? 0
        }()
        return primary + alt
    }

    var body: some View {
        let table = lookup   // 建一次,整板共用
        let mx = max(layout.clusters.flatMap(\.keys).map { count($0, in: table) }.max() ?? 1, 1)
        KeyboardBoardView(layout: layout) { k in cell(k, table: table, maxCount: mx) }
            // 滚动时整板一起移动，键帽的渐变、描边和阴影可合成一层。
            .drawingGroup()
    }

    // MARK: - Single keycap

    @ViewBuilder
    private func cell(_ k: KBKey, table: [UInt64: Int], maxCount mx: Int) -> some View {
        let c = count(k, in: table)
        let frac = Double(c) / Double(mx)
        let t = c > 0 ? log(Double(c) + 1) / log(Double(mx) + 1) : 0   // 对数压长尾,低频键也分得开
        let bg = c == 0 ? RKColor.noData : RKColor.ramp(RKColor.domKeys, t)   // 键盘热力 = domKeys 明度梯度
        // 文字深浅按底色**真实亮度**翻(不按 heat 阈值):domKeys 是亮 peach,中段(t≈0.4+)底色就够亮了,
        // 旧的 `t > 0.65` 翻得太晚 → 1/2/3/4/5/Q 这类中段暖键还顶着浅字、糊成一片。亮度 > 0.32 即翻深字。
        let bright = c > 0 && RKColor.rampLuminance(RKColor.domKeys, t) > 0.32

        ZStack {
            Rectangle().fill(bg)
            // 极淡的键帽倒角:顶一道微光、底一道暗影
            LinearGradient(stops: [
                .init(color: .white.opacity(0.05), location: 0),
                .init(color: .clear, location: 0.12),
                .init(color: .clear, location: 0.78),
                .init(color: .black.opacity(0.26), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            Text(k.label)
                .font(RKFont.mono(k.label.count > 1 ? 8 : 9.5, weight: .medium))
                .foregroundStyle(bright ? RKColor.onAccent : RKColor.textPrimary.opacity(0.9))  // 浅字提到 .9,冷键也清晰
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(.black.opacity(0.42), lineWidth: 1))
        // 只给真正主导的键(frac > 0.45,即≥最热键 45%)一圈克制的琥珀辉光
        .shadow(color: frac > 0.45 ? RKColor.domKeys.opacity(0.30 * frac) : .clear,
                radius: frac > 0.45 ? 1 + 3.5 * frac : 0)
        .onHover { inside in
            if inside {
                hovered = HeatHoverInfo(cellID: k.id, name: k.resolvedHelp, count: c)
            } else if hovered?.cellID == k.id {   // id 守卫:只清掉自己,滑到邻键不闪
                hovered = nil
            }
        }
    }
}
