import SwiftUI
import AppKit

/// RuaKey 终端/仪表盘配色 token —— 源真 `artwork/tokens.css`(v3.1)。
/// 全部硬编码深色,App 强制 dark、不跟随系统;不要在这里写 light 变体。
///
/// **色彩双轨制(v3.1 核心)** —— 一色相一语义,两条轨道互不越界:
/// - **A 轨「数据域色」**(dom* / cat*):颜色 = 数据身份,全 App 固定,**可填充**图表(柱/面积/环/热力)。
/// - **B 轨「状态/判断/成就」**(st* / jd* / ach*):颜色 = 系统状态或好坏,**只做小型标记**(灯/徽标/记录刻度线/描边),**绝不填充图表面积**。
///
/// 历史遗留:主强调色 token 名是 `amber`,实际值是 peach `#FAB387`(= `domKeys`)。`amber`/`green` 等
/// 旧名保留为别名以免全局改名;**新代码一律用语义名**(`domKeys`/`stLive`/`achGold` …)。
enum RKColor {
    // MARK: - 背景四层 + 文本三级(Catppuccin Mocha,不变)
    static let well       = Color(rkHex: 0x11111B)   // 凹陷面:仪表槽 / 输入框 / 图表深底 / 进度条轨道
    static let base       = Color(rkHex: 0x181825)   // 窗口底
    static let panel      = Color(rkHex: 0x1E1E2E)   // 卡片
    static let panelHover = Color(rkHex: 0x232336)   // 卡片 hover —— v3.1 抬至 #232336
    static let elevated   = Color(rkHex: 0x313244)   // 选中态 / 键帽面 / tooltip 底
    static let popover    = Color(rkHex: 0x24243A)   // 浮层(菜单 / popover / settings 窗口)

    static let textPrimary   = Color(rkHex: 0xCDD6F4)
    static let textSecondary = Color(rkHex: 0xA6ADC8)
    static let textTertiary  = Color(rkHex: 0x7F849C)
    static let subtext0      = Color(rkHex: 0x6C7086)   // Catppuccin Mocha subtext0 — 中灰
    static let surface1      = Color(rkHex: 0x45475A)   // Catppuccin Mocha surface1  — 深灰

    // MARK: - A 轨 · 数据域色(颜色 = 数据身份,可填充图表)
    static let domKeys   = Color(rkHex: 0xFAB387)   // peach    — 击键(= 品牌 accent = cat-1)
    static let domMouse  = Color(rkHex: 0x74C7EC)   // sapphire — 鼠标点击(= cat-2)
    static let domScroll = Color(rkHex: 0x89DCEB)   // sky      — 滚动行数(鼠标亲缘色;初版误用 green)
    static let domTime   = Color(rkHex: 0xCBA6F7)   // mauve    — 时长 / session / 活跃时间 / Rhythm(= cat-3)

    // 分类序列色(app / 设备等离散系列,按排名取 1…5,溢出归 other,"其他"桶永远最末)
    static let cat1 = domKeys                        // peach
    static let cat2 = domMouse                       // sapphire
    static let cat3 = domTime                        // mauve
    static let cat4 = Color(rkHex: 0xF5C2E7)         // pink
    static let cat5 = Color(rkHex: 0xB4BEFE)         // lavender
    static let catOther = Color(rkHex: 0x585B70)     // surface2
    /// 按排名取序列色:0→cat1 … 4→cat5,≥5 归 catOther。
    static func cat(_ rank: Int) -> Color {
        switch rank {
        case 0: return cat1; case 1: return cat2; case 2: return cat3
        case 3: return cat4; case 4: return cat5; default: return catOther
        }
    }

    // MARK: - B 轨 · 状态色(只做状态灯 / 徽标,绝不填充图表)
    static let stLive   = green                      // green  — 正在发生:listening 灯 / LIVE 读数 / 在线设备 / Granted
    static let stPaused = amberBright                // yellow — 暂停 / 需要注意(形态:窗口状态灯)
    static let stError  = err                        // red    — denied / 错误
    static let stIdle   = textTertiary               // gray   — 空闲 / 无数据

    // MARK: - B 轨 · 判断色(仅 ▲/▼ trend 徽标 + delta 文字;颜色跟随好坏而非增减)
    static let jdBetter = Color(rkHex: 0x94E2D5)     // teal   — 优于基线
    static let jdWorse  = Color(rkHex: 0xEBA0AC)     // maroon — 劣于基线

    // MARK: - B 轨 · 成就色(记录 / 达标 / 里程碑:奖杯、记录刻度线、Goal 金柱、milestone 脉冲)
    /// ⚠ yellow 是全表唯一共享色相(stPaused ＋ achGold),靠形态互斥消歧义(灯 vs 图表注记),勿再扩用。
    static let achGold = Color(rkHex: 0xF9E2AF)      // yellow

    // MARK: - 强调别名(UI chrome:导航选中 / 链接 / focus 环 = 主数据域色)
    static let amber       = domKeys                  // 历史别名 = domKeys(新代码用 domKeys)
    static let amberBright = Color(rkHex: 0xF9E2AF)   // yellow — 高态 / hot(= achGold 值)
    static let amberMid    = Color(rkHex: 0xC97A4F)   // 琥珀 ramp 中段 — 进度条渐变
    static let green       = Color(rkHex: 0xA6E3A1)   // green — 历史别名 = stLive(新代码用 stLive)
    static let onAccent    = Color(rkHex: 0x181825)   // 填在域色上的深色字
    static let err         = Color(rkHex: 0xF38BA8)   // red(= stError 值)

    // MARK: - 结构线
    static let separator    = Color(rkHex: 0xCDD6F4).opacity(0.07)  // line-soft(面板内分隔)
    static let border       = Color(rkHex: 0xCDD6F4).opacity(0.11)  // line(面板 / 键帽边)
    static let borderStrong = Color(rkHex: 0xCDD6F4).opacity(0.22)  // line-strong(hover 边)
    static let insetHi      = Color(rkHex: 0xCDD6F4).opacity(0.05)  // 卡片顶 1px 内高光(Soft Elevated)

    /// 强度可视化里「无数据 / 从未触发」的格子色 = elevated(v3.1 统一)。
    static let noData = elevated

    // MARK: - 热度 ramp(v3.1 · 一条规则替代旧四条)

    /// **热度 = 数据域色相的明度梯度** —— 暗底(noData 灰)→ 域色 → 近白热。
    /// 键盘热力走 `ramp(domKeys,·)`、鼠标点击走 `ramp(domMouse,·)`、session 走 `ramp(domTime,·)`。
    /// 看色相即知数据域,看明度即知强度;不再引入蓝→绿→黄→红多色温标,B 轨色绝不进 ramp。
    /// 无数据格由视图层判断(count==0 取 `noData`),不传 t 进来。
    ///
    /// 实现:在感知较均匀的 OKLab-近似空间里,从一个「暗冷底」插到域色、再插到近白热。
    /// 低段(t<0.55)暗底→域色,高段(t≥0.55)域色→近白,让中高强度更分得开。
    /// 域色 → sRGB 分量缓存。`ramp` 在热力图/时钟等逐格循环里被高频调用,NSColor 转换不便宜;
    /// Canvas 绘制都在主线程,这个非同步静态缓存只在主线程读写,安全。
    nonisolated(unsafe) private static var rampRGBCache: [Color: (Double, Double, Double)] = [:]
    private static func rampRGB(_ c: Color) -> (Double, Double, Double) {
        if let v = rampRGBCache[c] { return v }
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.98, green: 0.70, blue: 0.53, alpha: 1)
        let v = (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
        rampRGBCache[c] = v
        return v
    }

    static func ramp(_ domain: Color, _ t: Double) -> Color {
        let x = min(max(t, 0), 1)
        let (dr, dg, db) = rampRGB(domain)   // 缓存命中后零 NSColor 开销
        // 暗冷底(= bg-elevated 附近,带一点域色调) + 近白热端
        let (br, bg2, bb) = (0x22/255.0, 0x22/255.0, 0x2E/255.0)
        let (wr, wg, wb) = (1.0, 0.96, 0.92)
        func lerp(_ a: Double, _ b: Double, _ f: Double) -> Double { a + (b - a) * f }
        if x < 0.55 {
            let f = x / 0.55
            // 暗底 → 域色(低段平滑提亮饱和)
            let e = f * f * (3 - 2 * f)   // smoothstep,低值不至于一片黑
            return Color(.sRGB, red: lerp(br, dr, e), green: lerp(bg2, dg, e), blue: lerp(bb, db, e), opacity: 1)
        } else {
            let f = (x - 0.55) / 0.45
            // 域色 → 近白热
            return Color(.sRGB, red: lerp(dr, wr, f), green: lerp(dg, wg, f), blue: lerp(db, wb, f), opacity: 1)
        }
    }

    /// `ramp(domain, t)` 底色的感知亮度(0…1,Rec.709 加权)—— 给「底色上的文字该用深还是浅」做判据。
    /// 复用 `rampRGB` 缓存,不额外转 NSColor。和 `ramp` 用同一套插值,保证判断与实际底色一致。
    static func rampLuminance(_ domain: Color, _ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        let (dr, dg, db) = rampRGB(domain)
        let (br, bg2, bb) = (0x22 / 255.0, 0x22 / 255.0, 0x2E / 255.0)
        let (wr, wg, wb) = (1.0, 0.96, 0.92)
        func lerp(_ a: Double, _ b: Double, _ f: Double) -> Double { a + (b - a) * f }
        let r, g, b: Double
        if x < 0.55 {
            let f = x / 0.55, e = f * f * (3 - 2 * f)
            r = lerp(br, dr, e); g = lerp(bg2, dg, e); b = lerp(bb, db, e)
        } else {
            let f = (x - 0.55) / 0.45
            r = lerp(dr, wr, f); g = lerp(dg, wg, f); b = lerp(db, wb, f)
        }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

extension Color {
    /// 0xRRGGBB → Color(sRGB)。仅 token 层内部用。
    init(rkHex hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue:  Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
