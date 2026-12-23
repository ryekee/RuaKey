import SwiftUI
import AppKit
import CoreText
import os.log

/// RuaKey 字体角色 —— 源真 `artwork/tokens.css`(v3.1,9 级字号 scale)。
///
/// - **Departure Mono**(`display`):section 标题 / hero 数字。只有 Regular 一个字重,层级靠字号
///   + 域色 + 字距,不靠加粗。像素字小号发糊,**只许 d1/d2/d3 三档(≥20px)**。
/// - **SF Mono**(`mono`):一切行内 / 次级数字、表格数值、坐标轴、键帽标签、HID code。
/// - **SF Pro**(系统默认):正文 / 设置 / 菜单 / 说明 —— 直接用系统 `.body` 等,不在这里包。
///
/// 字号一律从 `RKType` 的 9 级里取,**新增字号必须先删一级**。
enum RKFont {
    /// Departure Mono 的 PostScript 名(已用 name table 核实)。
    static let displayPSName = "DepartureMono-Regular"
    /// BoutiqueBitmap9x9(精品点阵体 9×9,OFL)的 PostScript 名(name table 核实)。
    /// Departure Mono 没有 CJK 字形,简中/繁中/日文界面下 `display` 经 cascade 回落到这套像素字。
    static let cjkPixelPSName = "BoutiqueBitmap9x9_1.9_R"
    /// Saira Extra Condensed SemiBold 的 PostScript 名(mdls 核实)。菜单栏窄体读数用。
    static let condensedPSName = "SairaExtraCondensed-SemiBold"

    private static let log = Logger(subsystem: "com.ryekee.RuaKey", category: "Font")
    private static var didRegister = false

    /// 启动时调一次,把打包的 Departure Mono 注册进进程。失败则 `display` 自动回退系统字体。
    static func registerBundledFonts() {
        guard !didRegister else { return }
        didRegister = true
        register("DepartureMono-Regular", ext: "otf")
        register("SairaExtraCondensed-SemiBold", ext: "ttf")   // 菜单栏窄体读数
        register("BoutiqueBitmap9x9_1.9", ext: "ttf")          // display 的 CJK 回落像素字 (OFL)
    }

    private static func register(_ name: String, ext: String) {
        let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
        guard let url else {
            log.error("\(name).\(ext) not found in bundle")
            return
        }
        var err: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &err) {
            log.error("register \(name) failed: \(String(describing: err?.takeRetainedValue()))")
        }
    }

    /// 展示字体(Departure Mono)。`fixedSize` 不跟随 Dynamic Type —— 终端美学要固定网格感。
    /// 拉丁/数字仍是 Departure Mono;CJK 字形经 cascade 回落 BoutiqueBitmap9x9,
    /// 避免系统默认回落 PingFang 打破像素质感。cascade 只 display 用——mono/正文的小字号
    /// 像素 CJK 会糊,走系统 CJK 回落(同 Departure Mono「≥20px 才用」的既有规矩)。
    static func display(_ size: CGFloat) -> Font {
        if let cached = displayCache[size] { return cached }
        let desc = NSFontDescriptor(name: displayPSName, size: size).addingAttributes([
            .cascadeList: [NSFontDescriptor(name: cjkPixelPSName, size: size)]
        ])
        let font: Font
        if let nsFont = NSFont(descriptor: desc, size: size) {
            font = Font(nsFont as CTFont)
        } else {
            font = .custom(displayPSName, fixedSize: size)
        }
        displayCache[size] = font
        return font
    }

    /// display 的 NSFont 匹配不便宜,按字号缓存(主线程专用,同 RKColor.rampRGBCache)。
    private static var displayCache: [CGFloat: Font] = [:]

    /// 等宽数据字体(SF Mono)。
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// 窄体(Saira Extra Condensed)—— 菜单栏读数等极窄空间。SwiftUI Font。
    static func condensed(_ size: CGFloat) -> Font {
        .custom(condensedPSName, fixedSize: size)
    }

    /// 窄体的 AppKit NSFont 版 —— 把读数画进 template NSImage 时用。失败回退等宽系统字。
    static func nsCondensed(_ size: CGFloat) -> NSFont {
        NSFont(name: condensedPSName, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .semibold)
    }

    // MARK: - 字号 scale(9 级,源真 tokens.css)

    /// DESIGN.md v3.1 的 9 级字号。三族字体各管一段,新增字号先删一级。
    /// 用法:`RKFont.display(RKType.d2)` / `RKFont.mono(RKType.m1, weight: .semibold)` 等。
    enum RKType {
        // Departure Mono(展示)—— 只许这三档,均 ≥20px
        static let d1: CGFloat = 44   // hero 数字(仪表盘首屏唯一)
        static let d2: CGFloat = 28   // 卡片主数值(域色 + 微辉光)
        static let d3: CGFloat = 20   // section 标题(全大写 +0.05em)
        // SF Mono(行内数据)
        static let m1: CGFloat = 14   // 行内主数据、表格数值(常配 .semibold)
        static let m2: CGFloat = 12   // 次级数据、图例、tooltip 主行
        static let m3: CGFloat = 10   // 轴刻度、坐标(最小,仅图表内)
        // SF Pro(正文)
        static let b1: CGFloat = 14   // 正文、设置项
        static let b2: CGFloat = 13   // 说明、caption(text-3)
        static let l1: CGFloat = 11   // 卡片头标签、控件文字(全大写 +0.08em)
    }
}
