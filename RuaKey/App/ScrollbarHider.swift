import AppKit

// ponytail: 全 app 永不显示滚动条(用户要求:滚动时也不出现)。没有系统偏好能做到「never」
// —— AppleShowScrollBars 只有 Automatic/WhenScrolling/Always,WhenScrolling 也会在滚动时闪一下;
// 且逐个 SwiftUI ScrollView 贴 .scrollIndicators 覆盖不到 List/Table/未来新视图。所以一处 swizzle
// NSScrollView.tile(),每次布局把 scroller 控件关掉。hasVerticalScroller=false 只去掉控件本身,
// 滚轮/触控板手势照常滚动。tile 每次 relayout 都跑 → 自愈(SwiftUI 重新打开也会被关回)。
// 升级路径:哪天要按视图区分显隐,删掉这里改成 per-view 的 scrollerStyle 控制。
enum ScrollbarHider {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        guard
            let orig = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.tile)),
            let repl = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.rk_tile))
        else { return }
        method_exchangeImplementations(orig, repl)
    }
}

private extension NSScrollView {
    @objc func rk_tile() {
        // 只在为 true 时置 false —— 稳态下跳过 setter,不 thrash、不递归。
        if hasVerticalScroller { hasVerticalScroller = false }
        if hasHorizontalScroller { hasHorizontalScroller = false }
        rk_tile()   // 已 exchange → 调原始 tile()
    }
}

#if DEBUG
enum ScrollbarHiderSelfCheck {
    @MainActor static func run() {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        sv.hasVerticalScroller = true
        sv.tile()
        assert(!sv.hasVerticalScroller, "ScrollbarHider: tile() 没关掉 scroller —— swizzle 未生效")
    }
}
#endif
