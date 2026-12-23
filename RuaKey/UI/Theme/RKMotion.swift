import SwiftUI

/// 动效 token —— 统一的「数值/进度生长」曲线,样式唯一来源(改这一处全局生效)。
enum RKMotion {
    static let curveDraw = Animation.easeOut(duration: 0.60)
    static let curveMorph = Animation.spring(duration: 0.60, bounce: 0.22)
    static let dashboardUpdate = Animation.spring(duration: 0.30, bounce: 0.22)
    static let selection = Animation.spring(duration: 0.22, bounce: 0.05)
    static let press = Animation.easeOut(duration: 0.10)
    static let tooltipIn = Animation.easeOut(duration: 0.18)
    static let tooltipOut = Animation.easeOut(duration: 0.12)
    static let disclosureOpen = Animation.easeOut(duration: 0.26)
    static let disclosureClose = Animation.easeInOut(duration: 0.13).delay(0.05)
    static let disclosureReveal = Animation.easeOut(duration: 0.15).delay(0.06)
    static let disclosureHide = Animation.easeOut(duration: 0.08)
    static let scrollEdge = Animation.spring(duration: 0.12, bounce: 0.20)
    static let reflow = Animation.easeInOut(duration: 0.26)
    static let goalBadge = Animation.spring(duration: 0.192, bounce: 0.22)
    static let goalBadgeDelay = Duration.milliseconds(168)

    // Dynamic Island-inspired starting values, not Apple's private tuning constants.
    static let briefExpandDuration: TimeInterval = 0.46
    static let briefExpandBounce: Double = 0.12
    static let briefCollapseDuration: TimeInterval = 0.36
    static let briefCollapseBounce: Double = 0.08
    static let briefContentDelay: TimeInterval = 0.08
    static let briefContentFadeIn: TimeInterval = 0.16
    static let briefContentFadeOut: TimeInterval = 0.10
    static let briefReducedMotionFade: TimeInterval = 0.15

    /// 数值与进度的生长/跳动曲线:先快后慢 + 末尾轻微过冲回弹。
    /// 用于:进度条(`RKProgressBar`)初次加载生长 + 值变化、各 tab 切 range/日期时横条生长 +
    /// 数字 `contentTransition(.numericText())` 跳动、柱状图(`RKBars`/`RKBarSparkline`)初次生长 +
    /// 数据变时柱高的值插值过渡(旧高→新高,不收空)。
    /// 用户 2026-06-04 用 `design/anim-timing-playground.html` 调定。
    static let grow: Animation = .timingCurve(0.5, 0, 0.23, 1.1, duration: 0.3)

    /// 面积/曲线类图表的「描入/淡入」入场动画。比旧的 0.8–0.9s 短一半 —— 这些图每帧都要重算
    /// Catmull-Rom 平滑路径(`appendSmoothCurve`),时长越长,弱核显(Intel)上多图同开时掉帧窗口越大。
    /// 0.5s 仍是平滑入场、观感更利落。用于 RKArea / RKStackedArea / RKLineSparkline。
    static let draw: Animation = .easeOut(duration: 0.5)
}


extension EnvironmentValues {
    /// Only the Dashboard opts into its reviewed motion; other users keep the shared grow curve.
    @Entry var rkValueAnimation: Animation? = RKMotion.grow
}
