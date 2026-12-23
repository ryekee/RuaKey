import AppKit

/// 将菜单栏状态图标和读数合成为一张 template NSImage。
///
/// 为什么用 template 图而不是 SwiftUI Text:app 全局强制 `.darkAqua`,直接渲染的文字在
/// **浅色菜单栏会永远白字、看不见**。template 图只有 alpha,由系统按菜单栏明暗自动染黑/白
/// —— 与状态图标(isTemplate)同一机制。菜单栏一律单色(用户确认不上彩)。
@MainActor
enum MenuBarImageRenderer {
    /// 菜单栏内容标准高度(点)。
    static let height: CGFloat = 18
    /// 状态图标与数值之间的间隙。
    static let gap: CGFloat = 3
    /// 数值文本左右对称留白 —— 不贴边,横向居中观感。
    static let textHPad: CGFloat = 3

    private struct GoalCacheKey: Hashable {
        let scale100: Int
        let fillPixels: [Int]
    }

    /// Goal 条只有 14pt 高。按最终设备像素量化后，同一档位的逐键变化肉眼不可见，
    /// 直接复用已经栅格化的 template 图，避免每次击键都重建 NSImage/NSBezierPath。
    private static var goalCache: [GoalCacheKey: NSImage] = [:]

    /// - icon: 状态图标 template 图;nil 表示不画状态图标。
    /// - text: 数值文本;nil 表示只画状态图标。
    /// - font: 数值字体(Saira 窄体)。
    /// 返回的图 `isTemplate = true`,交由菜单栏按明暗染色。文本在图内横竖均居中。
    static func image(icon: NSImage?, text: String?, font: NSFont) -> NSImage {
        let h = height
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let textW = text.map { ceil(($0 as NSString).size(withAttributes: attrs).width) } ?? 0
        let iconWidth: CGFloat = icon != nil ? h : 0
        let spacing: CGFloat = (icon != nil && text != nil) ? gap : 0
        let textSlotW = text != nil ? textW + textHPad * 2 : 0   // 文本槽含对称留白
        let w = max(1, iconWidth + spacing + textSlotW)

        // flipped: true → draw(at:) 用左上原点(屏幕式坐标);图标也必须尊重这个坐标系，否则上下颠倒。
        let img = NSImage(size: NSSize(width: w, height: h), flipped: true) { _ in
            var x: CGFloat = 0
            if let icon {
                icon.draw(in: NSRect(x: 0, y: 0, width: h, height: h),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += h + spacing
            }
            if let text {
                // 垂直居中:按 cap-height 居中(数字/大写键帽视觉居中),不用含 descent 的整行高。
                let ty = h / 2 - font.ascender + font.capHeight / 2
                // 水平居中:文本在自己的槽(含对称留白)内居中。
                let tx = x + textHPad
                (text as NSString).draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Goal 图标 —— N 条并排竖向胶囊进度条(template,菜单栏自动黑/白染色),整图 18×18 方形。
    /// `fills` 自左向右,各 0…1,从底向上填充;满 = 到目标。最后一条(odo)略宽。
    /// 轨道用低 alpha(浅)、填充用满 alpha(实);填充裁进胶囊形,底部圆角永远跟轨道一致、顶端按液面平切。
    static func goalBars(_ fills: [Double]) -> NSImage {
        let s = height                       // 18,方形
        let barLen: CGFloat = 14, barGap: CGFloat = 2.5
        let trackAlpha: CGFloat = 0.30, fillAlpha: CGFloat = 1.0
        let scale = max(1, NSScreen.main?.backingScaleFactor ?? 2)
        let fillPixels = fills.map { raw -> Int in
            guard raw.isFinite else { return -1 }
            return Int((CGFloat(min(max(raw, 0), 1)) * barLen * scale).rounded())
        }
        let cacheKey = GoalCacheKey(scale100: Int((scale * 100).rounded()), fillPixels: fillPixels)
        if let cached = goalCache[cacheKey] { return cached }
        let quantizedFills = fillPixels.map { px -> CGFloat in
            px < 0 ? .nan : CGFloat(px) / (barLen * scale)
        }
        let n = max(fills.count, 1)
        // 每条宽度:最后一条(odo)略宽,其余(KPM)standard
        func thick(_ i: Int) -> CGFloat { i == n - 1 ? 8 : 5 }
        let blockW = (0..<n).reduce(CGFloat(0)) { $0 + thick($1) } + CGFloat(n - 1) * barGap
        let leftX = max(0, (s - blockW) / 2)
        let botY = (s - barLen) / 2          // y-up:竖条底边

        let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            var x = leftX
            for (i, raw) in quantizedFills.enumerated() {
                let bt = thick(i)
                // 轨道(浅)
                let track = NSBezierPath(roundedRect: NSRect(x: x, y: botY, width: bt, height: barLen),
                                         xRadius: bt / 2, yRadius: bt / 2)
                NSColor.black.withAlphaComponent(trackAlpha).setFill()
                track.fill()
                // 填充(实)从底向上 —— 裁进胶囊轨道形
                if raw.isFinite {
                    let f = CGFloat(min(max(raw, 0), 1))
                    if f > 0 {
                        let ctx = NSGraphicsContext.current
                        ctx?.saveGraphicsState()
                        track.setClip()
                        NSColor.black.withAlphaComponent(fillAlpha).setFill()
                        NSRect(x: x, y: botY, width: bt, height: barLen * f).fill()
                        ctx?.restoreGraphicsState()
                    }
                }
                x += bt + barGap
            }
            return true
        }
        img.isTemplate = true
        goalCache[cacheKey] = img
        return img
    }
}
