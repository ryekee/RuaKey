import AppKit
import QuartzCore

/// Core Animation 彩带:用 `CAEmitterLayer` 在 render server 上跑粒子,**不依赖窗口焦点、
/// 不依赖 SwiftUI 重绘**,所以 RuaKey 前台后台都能动。
///
/// 取代早先的 `TimelineView(.animation)` + `Canvas`(SwiftUI)——那套在「非 key 的 NSPanel
/// 里裸 NSHostingView」中不驱动逐帧动画:面板能上屏(背景色画得出来),但 Canvas 的时间不前进、
/// 粒子永远停在屏外,表现为「彩带逻辑跑了却什么都看不到」。
///
/// 发射方式:以用户设置的 **HUD 位置**(6 角/中位)为起点,朝屏幕中心方向喷出一个宽锥,
/// 再由重力自由落体落到屏幕底部 —— 像一门架在 HUD 位置的彩带礼炮。
final class ConfettiLayerView: NSView {
    /// 节日多色(Catppuccin accents,与原 ConfettiView 同色板)。
    private static let palette: [NSColor] = [
        NSColor(srgbRed: 0xFA/255.0, green: 0xB3/255.0, blue: 0x87/255.0, alpha: 1),
        NSColor(srgbRed: 0xF9/255.0, green: 0xE2/255.0, blue: 0xAF/255.0, alpha: 1),
        NSColor(srgbRed: 0xA6/255.0, green: 0xE3/255.0, blue: 0xA1/255.0, alpha: 1),
        NSColor(srgbRed: 0x74/255.0, green: 0xC7/255.0, blue: 0xEC/255.0, alpha: 1),
        NSColor(srgbRed: 0x89/255.0, green: 0xB4/255.0, blue: 0xFA/255.0, alpha: 1),
        NSColor(srgbRed: 0xCB/255.0, green: 0xA6/255.0, blue: 0xF7/255.0, alpha: 1),
        NSColor(srgbRed: 0xF3/255.0, green: 0x8B/255.0, blue: 0xA8/255.0, alpha: 1),
        NSColor(srgbRed: 0xEB/255.0, green: 0xA0/255.0, blue: 0xAC/255.0, alpha: 1),
    ]

    /// HUD 锚点离屏幕边的留白(约对齐 HUDController 的 m=24 + 半个 HUD 高)。
    private static let inset: CGFloat = 56

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    /// 放一阵彩带:从 `corner` 对应的屏上点喷出,朝屏幕中心方向的宽锥 + 重力自由落体。
    /// 约 0.22s 爆发后停产,已生成的继续飞落。非翻转 NSView 层 → 原点左下、+y 向上。
    func burst(duration: Double, corner: AppState.HUDCorner) {
        guard let host = layer else { return }
        host.sublayers?.removeAll()   // 清掉上一次的 emitter

        let W = bounds.width, H = bounds.height
        let m = Self.inset
        let x: CGFloat
        switch corner {
        case .topLeft, .bottomLeft:     x = m
        case .topCenter, .bottomCenter: x = W / 2
        case .topRight, .bottomRight:   x = W - m
        }
        let y: CGFloat   // 非翻转:+y 向上,top 在高处
        switch corner {
        case .topLeft, .topCenter, .topRight:          y = H - m
        case .bottomLeft, .bottomCenter, .bottomRight: y = m
        }
        // 锥心方向:从起点指向屏幕中心(非翻转坐标,+y 上)。
        // 底部起点 → 朝上喷(再被重力拉回 = 礼炮);顶部起点 → 朝下喷。
        let direction = atan2(H / 2 - y, W / 2 - x)

        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .point
        emitter.emitterPosition = CGPoint(x: x, y: y)
        emitter.emitterSize = CGSize(width: 6, height: 6)
        emitter.renderMode = .unordered
        emitter.birthRate = 1
        emitter.beginTime = CACurrentMediaTime()
        emitter.emitterCells = Self.palette.map {
            Self.makeCell(color: $0, duration: duration, direction: direction, screenH: H)
        }
        host.addSublayer(emitter)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak emitter] in
            emitter?.birthRate = 0   // 停产,已生成的继续飞落
        }
    }

    private static func makeCell(color: NSColor, duration: Double, direction: CGFloat, screenH: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = pieceImage(color: color)
        cell.birthRate = 110
        cell.lifetime = Float(duration + 4.0)
        cell.velocity = screenH * 0.78            // 初速随屏高自适应(比之前慢一点,不那么窜)
        cell.velocityRange = screenH * 0.40
        cell.emissionLongitude = direction        // 朝屏幕中心
        cell.emissionRange = .pi * 0.55           // ~99° 宽锥,喷洒更分散
        cell.yAcceleration = -screenH * 0.6       // 重力向下(-y),落得更飘
        cell.spin = 3.2
        cell.spinRange = 5
        cell.scale = 1.0
        cell.scaleRange = 0.5
        return cell
    }

    /// 单片彩带:小圆角矩形,染成 `color`。
    private static func pieceImage(color: NSColor) -> CGImage? {
        let size = NSSize(width: 9, height: 14)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 1.5, yRadius: 1.5).fill()
        image.unlockFocus()
        var rect = NSRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
