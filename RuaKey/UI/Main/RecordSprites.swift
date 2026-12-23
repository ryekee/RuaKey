import SwiftUI

/// 一个 8-bit 像素形象：网格 + 自带迷你 palette。混合配色（主体 Mocha 域色 + 1–2 标志色）。
/// rows 每个字符 = palette 的 key；空格 = 透明。所有 sprite 固定 24×24。
struct PixelSprite {
    let palette: [Character: Color]
    let rows: [String]
}

/// 叠加布局的纯数学（独立出来便于自检）。count = ratioBelow（4.2 = 4.2 个参照物）。
/// 返回：full 个实心 + 一个按小数部分降透明的 partial（0 表示无）+ 超上限时的溢出标签。
func spriteStackLayout(count: Double, cap: Int = 8) -> (full: Int, partial: Double, overflow: String?) {
    guard count > 0 else { return (0, 0, nil) }
    if count < 1 { return (0, count, nil) }                 // 如 tempo 的 0.25 蜂鸟 → 1 个半透明
    let whole = Int(count.rounded(.down))
    if whole > cap {
        let s = count >= 100 ? String(format: "×%.0f", count) : String(format: "×%.1f", count)
        return (cap, 0, s)
    }
    let frac = count - Double(whole)
    return (whole, frac > 0.05 ? frac : 0, nil)
}

#if DEBUG
enum RecordSpriteSelfCheck {
    static func run() {
        assert(spriteStackLayout(count: 0).full == 0)
        let low = spriteStackLayout(count: 0.25)
        assert(low.full == 0 && abs(low.partial - 0.25) < 0.001 && low.overflow == nil)
        let mid = spriteStackLayout(count: 4.2)
        assert(mid.full == 4 && mid.partial > 0.15 && mid.overflow == nil)
        let over = spriteStackLayout(count: 50)
        assert(over.full == 8 && over.overflow != nil)
    }
}
#endif

// MARK: - RKPixelSprite renderer

/// 像素 sprite 渲染：每个非空字符画一个 scale×scale 的实心方块。整数 scale，无抗锯齿。
struct RKPixelSprite: View {
    let sprite: PixelSprite
    var scale: CGFloat = 3
    init(_ sprite: PixelSprite, scale: CGFloat = 3) { self.sprite = sprite; self.scale = scale }

    var body: some View {
        let cols = sprite.rows.map(\.count).max() ?? 0
        let rows = sprite.rows.count
        Canvas { ctx, _ in
            for (y, line) in sprite.rows.enumerated() {
                for (x, ch) in line.enumerated() where ch != " " {
                    guard let color = sprite.palette[ch] else { continue }
                    let rect = CGRect(x: CGFloat(x) * scale, y: CGFloat(y) * scale, width: scale, height: scale)
                    ctx.fill(Path(rect), with: .color(color))
                }
            }
        }
        .frame(width: CGFloat(cols) * scale, height: CGFloat(rows) * scale)
    }
}

// MARK: - SpriteStack

/// 在记录旁横排叠加 N 份同一 sprite。小数 → 末个降透明；超上限 → 截断 + 溢出标签。
struct SpriteStack: View {
    let sprite: PixelSprite
    let count: Double
    var spriteScale: CGFloat = 3
    init(_ sprite: PixelSprite, count: Double, spriteScale: CGFloat = 3) {
        self.sprite = sprite; self.count = count; self.spriteScale = spriteScale
    }

    var body: some View {
        let layout = spriteStackLayout(count: count)
        HStack(spacing: spriteScale) {
            ForEach(0..<layout.full, id: \.self) { _ in RKPixelSprite(sprite, scale: spriteScale) }
            if layout.partial > 0 {
                RKPixelSprite(sprite, scale: spriteScale).opacity(0.2 + 0.8 * layout.partial)
            }
            if let overflow = layout.overflow {
                Text(overflow).font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
            }
        }
    }
}

// MARK: - MotionTrail

/// 残影动势：同一 sprite 叠加 N 份、横向错位 ~42%，最前一只实心、往后渐隐——读作「速度」。
/// 用于 TEMPO 速度卡。count<1 → 单只按比例降透明；超上限 → 截断 + ×N 标签。
struct MotionTrail: View {
    let sprite: PixelSprite
    let count: Double
    var scale: CGFloat = 5
    var cap: Int = 6
    private let overlap: CGFloat = 0.42

    var body: some View {
        let layout = spriteStackLayout(count: count, cap: cap)
        let n = layout.full
        let cols = CGFloat(sprite.rows.map(\.count).max() ?? 0)
        let w = cols * scale
        HStack(spacing: 8) {
            if n == 0 && layout.partial > 0 {
                RKPixelSprite(sprite, scale: scale).opacity(0.25 + 0.75 * layout.partial)
            } else if n > 0 {
                ZStack(alignment: .leading) {
                    ForEach(0..<n, id: \.self) { i in
                        RKPixelSprite(sprite, scale: scale)
                            .opacity(trailOpacity(i, n))
                            .offset(x: CGFloat(i) * w * overlap)
                    }
                }
                .frame(width: w + CGFloat(max(n - 1, 0)) * w * overlap, alignment: .leading)
            }
            if let overflow = layout.overflow {
                Text(overflow).font(RKFont.mono(13)).foregroundStyle(RKColor.textSecondary)
            }
        }
    }

    /// 后排（i 小）淡、前排（i = n-1）实心。
    private func trailOpacity(_ i: Int, _ n: Int) -> Double {
        guard n > 1 else { return 1 }
        if i == n - 1 { return 1 }
        return 0.2 + 0.5 * Double(i) / Double(n - 1)
    }
}

// MARK: - RecordSprite library

enum RecordSprite {
    /// 占位：一个带「?」的方框，提示「sprite 待画」。复杂形象（cheetah/hp/...）先用它。
    static let placeholder = PixelSprite(
        palette: ["#": RKColor.textTertiary, "?": RKColor.domKeys],
        rows: [
            "########################",
            "#                      #",
            "#         ????         #",
            "#        ?    ?        #",
            "#             ?        #",
            "#           ?          #",
            "#          ?           #",
            "#          ?           #",
            "#                      #",
            "#          ?           #",
            "#                      #",
            "########################",
        ]
    )

    // MARK: Real sprites

    /// 珠峰 — 深灰岩体 + achGold 雪顶（24 宽 × 20 高）
    static let everest = PixelSprite(
        palette: [
            "^": RKColor.achGold,          // 雪顶
            "s": RKColor.textPrimary,        // 浅灰冰雪肩
            "r": RKColor.subtext0,          // 中灰岩
            "d": RKColor.surface1,          // 深灰岩
            "b": RKColor.elevated,          // 最暗岩
        ],
        rows: [
            "          ^^^           ",  // 0  雪顶
            "         ^^^^^          ",  // 1
            "        ^^^s^^^         ",  // 2
            "       ^^^sss^^^        ",  // 3
            "      ^^^sssss^^        ",  // 4  肩
            "     ^^ssssssrr^        ",  // 5
            "    ^^^srrrrrrrr^       ",  // 6
            "   ^^rrrrrrrrddd^^      ",  // 7
            "  ^^rrrrrrdddddddr^     ",  // 8
            " ^^rrrddddddddddddr^    ",  // 9
            "^^rddddddddddbbbddd^    ",  // 10
            "^rddddddbbbbbbbbbbdr    ",  // 11
            "dddddbbbbbbbbbbbbbbd    ",  // 12
            "ddbbbbbbbbbbbbbbbbb     ",  // 13
            "bbbbbbbbbbbbbbbb        ",  // 14
            "bbbbbbbbbbbbb           ",  // 15
            "bbbbbbbbbb              ",  // 16
            "bbbbbbb                 ",  // 17
            "bbbbb                   ",  // 18
            "bb                      ",  // 19
        ]
    )

    /// 月球 — 暖灰圆盘 + 几个陨石坑暗点（24 宽 × 24 高）
    static let moon = PixelSprite(
        palette: [
            "O": RKColor.textPrimary,        // 亮面月球白
            "o": RKColor.textSecondary,     // 次亮
            "m": RKColor.textTertiary,      // 中灰
            "c": RKColor.catOther,          // 陨石坑暗
            "d": RKColor.surface1,          // 暗边
        ],
        rows: [
            "        ooOOOOoo        ",  // 0
            "      ooOOOOOOOOoo      ",  // 1
            "     oOOOOOOOOOOOOo     ",  // 2
            "    oOOOcOOOOOOOOOOo    ",  // 3  左上陨石坑
            "   oOOOOOOOOOmOOOOOoo   ",  // 4
            "   oOOOOOOOmmOOOOOOoo   ",  // 5
            "  oOOOOOOOOOOOOOOOOOo   ",  // 6
            "  oOOcOOOOOOOOOOOOOOo   ",  // 7  中陨石坑
            "  oOOOOOOOOOOOOOmOOOo   ",  // 8
            " oOOOOOOOOOOOOmmOOOOoo  ",  // 9
            " oOOOOOOOOOOOOOOOOOOoo  ",  // 10
            " oOOOOOOOOOOOOOOOOOOdo  ",  // 11
            " oOOOOOOOOcOOOOOOOOOdo  ",  // 12  右陨石坑
            " oOOOOOOOOOOOOOOOOOddo  ",  // 13
            "  oOOOOOOOOOOOOOOOddo   ",  // 14
            "  oOOOOOOOOOOOOOOdddo   ",  // 15
            "  omOOOOOOOOOOOOddddo   ",  // 16
            "   omOOOOOOOOOOddddo    ",  // 17
            "   oommOOOOOOdddddo     ",  // 18
            "    ooommOOddddddo      ",  // 19
            "     oooddddddddo       ",  // 20
            "      odddddddo         ",  // 21
            "       oddddo           ",  // 22
            "        odd             ",  // 23
        ]
    )

    // MARK: Named sprites

    /// 共享调色板（混合配色：主体 Mocha 灰阶 + 1–2 标志色，全部走 RKColor token，无裸 hex）。
    /// everest/moon 用各自的 inline palette，不走这张。
    static let pal: [Character: Color] = [
        "W": RKColor.textPrimary, "L": RKColor.textSecondary, "G": RKColor.textTertiary,
        "M": RKColor.subtext0, "D": RKColor.surface1, "K": RKColor.elevated, "X": RKColor.catOther,
        "O": RKColor.domKeys, "N": RKColor.amberMid, "Y": RKColor.achGold,
        "R": RKColor.err, "r": RKColor.jdWorse,
        "B": RKColor.domMouse, "S": RKColor.domScroll, "P": RKColor.domTime,
        "T": RKColor.jdBetter, "I": RKColor.cat4, "V": RKColor.cat5,
    ]

    // —— TEMPO（自然界节拍）——

    /// 心 — 红心 + 暗红阴影
    static let heart = PixelSprite(palette: pal, rows: [
        "                        ",
        "   RRR       RRR        ",
        "  RRRRR     RRRRR       ",
        " RRRRRRR   RRRRRRR      ",
        "RRRRRRRRR RRRRRRRRr     ",
        "RRRRRRRRRRRRRRRRRrr     ",
        "RRRRRRRRRRRRRRRRrrr     ",
        " RRRRRRRRRRRRRRrrr      ",
        "  RRRRRRRRRRRrrrr       ",
        "   RRRRRRRRrrrrr        ",
        "    RRRRRRrrrrr         ",
        "     RRRRrrrr           ",
        "      RRrrr             ",
        "       Rr               ",
    ])

    /// 马 — 棕色奔马侧影
    static let horse = PixelSprite(palette: pal, rows: [
        "                  NNN   ",
        "                 NNNNN  ",
        "                NNNN N  ",
        "         NN     NNNN    ",
        "        NNNNNNNNNNNN    ",
        "       NNNNNNNNNNNN     ",
        "   N  NNNNNNNNNNNNN     ",
        "  NNNNNNNNNNNNNNNNN     ",
        " NNNNNNNNNNNNNNNNNN     ",
        " NNNNNNNNNNNNNNNNN      ",
        " NNNNNNNNNNNNNNNNN      ",
        "  N  NN  NNN  N NN      ",
        "  N  NN   NN  N NN      ",
        "  N  N    N   N  N      ",
        "  N  N    N   N  N      ",
    ])

    /// 猎豹 — 橙黄身 + 黑斑
    static let cheetah = PixelSprite(palette: pal, rows: [
        "                    KK  ",
        "                   OOK  ",
        "                   OKO  ",
        "       OOOOOOOOOOOOOO   ",
        "      OOKOOKOOKOOKOO    ",
        "     OOOOOOOOOOOOOO     ",
        "    OOKOOKOOKOOKOOK     ",
        "   OOOOOOOOOOOOOOO      ",
        "   OKOOKOOKOOKOOO       ",
        "   OOOOOOOOOOOOO        ",
        "   O O  O O  O O        ",
        "   O O  O O  O O        ",
        "   K K  K K  K K       N",
        "                      NN",
    ])

    /// 冲刺者 — 蓝衣奔跑小人
    static let sprinter = PixelSprite(palette: pal, rows: [
        "          WWW           ",
        "         WWWWW          ",
        "         WWWWW          ",
        "      B   WWW   B       ",
        "       B BBBB B         ",
        "        BBBBBB          ",
        "       B BBBB BB        ",
        "      B  BBBB   B       ",
        "         BB BB          ",
        "        OO   OO         ",
        "       OO     OO        ",
        "      OO       OO       ",
        "     OO         O       ",
        "    OO          OO      ",
        "   WW            WW     ",
    ])

    /// 蜂鸟 — 青绿身 + 红喉
    static let hummingbird = PixelSprite(palette: pal, rows: [
        "                        ",
        "             TTT        ",
        "            TTTTT       ",
        "           TTTTTT  K    ",
        "    TT    TTTTTTT       ",
        "   TTTT  TTTTTTT        ",
        "  TTTTTTTTTTTTT         ",
        "   TTTTTTTTTRRT         ",
        "    TTTTTTTRRRR         ",
        "     TT  TTRRR          ",
        "          TT            ",
        "         NN             ",
        "        NN              ",
        "       N                ",
    ])

    /// 蜜蜂 — 黄黑条纹身 + 淡紫翅
    static let bee = PixelSprite(palette: pal, rows: [
        "                        ",
        "        VVV  VVV        ",
        "       VVVVVVVVVV       ",
        "        VVV  VVV        ",
        "   KKK YYKKYYKKYYK      ",
        "  KKKKKYYKKYYKKYYKK     ",
        "  KWKKKYYKKYYKKYYKKK    ",
        "  KKKKKYYKKYYKKYYKK     ",
        "   KKK YYKKYYKKYYK      ",
        "          K  K  K K     ",
    ])

    /// 蚊子 — 灰身 + 长翅 + 细腿
    static let mosquito = PixelSprite(palette: pal, rows: [
        "                        ",
        "          LLLLLL        ",
        "         LLLLLLLLL      ",
        "      G   LLLLLLLL      ",
        "       G   MMM          ",
        "    G   G MMMMM         ",
        "     G  GMMMMMMM        ",
        "      G  MM   GG        ",
        "   G   GG  G    G       ",
        "  G   G    G     G      ",
        " G   G      G     G     ",
    ])

    // —— MILEAGE（地标）——

    /// 长颈鹿 — 长脖 + 角 + 斑块
    static let giraffe = PixelSprite(palette: pal, rows: [
        "      N   N             ",
        "      NNNNN             ",
        "     NNNNNN             ",
        "     NN NNN             ",
        "        ONN             ",
        "        NNO             ",
        "        ONN             ",
        "        NNO             ",
        "        ONN             ",
        "       NNNNN            ",
        "      NOONNNN           ",
        "     NNNOONNNN          ",
        "     ONNNNNOON          ",
        "     NNONNONNN          ",
        "     NN N  N N          ",
        "     NN N  N N          ",
        "     N  N  N  N         ",
    ])

    /// 哈利法塔 — 灰色尖塔
    static let burj = PixelSprite(palette: pal, rows: [
        "           W            ",
        "           W            ",
        "          GWG           ",
        "          GWG           ",
        "         GGWGG          ",
        "         GLWLG          ",
        "        GGLWLGG         ",
        "        GLLWLLG         ",
        "       GGLLWLLGG        ",
        "       GLLLWLLLG        ",
        "      GGLLLWLLLGG       ",
        "      GDLLLWLLLDG       ",
        "     GGDLLLWLLLDGG      ",
        "     GDDLLLWLLLDDG      ",
        "    GGDDLLLWLLLDDGG     ",
        "    GDDDLLLWLLLDDDG     ",
        "   GGDDDLLLWLLLDDDGG    ",
    ])

    /// 马拉松 — 黑白终点旗
    static let marathon = PixelSprite(palette: pal, rows: [
        "   WKWKWKWK             ",
        "   KWKWKWKW             ",
        "   WKWKWKWK             ",
        "   KWKWKWKW             ",
        "   WKWKWKWK             ",
        "   KWKWKWKW             ",
        "   G                    ",
        "   G                    ",
        "   G                    ",
        "   G                    ",
        "   G                    ",
        "  GGGGG                 ",
    ])

    /// 地球 — 蓝海 + 青绿陆
    static let earth = PixelSprite(palette: pal, rows: [
        "        BBBSSBB         ",
        "      BBTTBBBSSBB       ",
        "     BTTTTBBBBBSSB      ",
        "    BBTTTBBBBTTBBBB     ",
        "   BBBBBBBBBTTTTBBBB    ",
        "   BSBBBBBBBTTTBBBBB    ",
        "  BSSBBTTBBBBBBBBTBB    ",
        "  BBBBTTTTBBBBBBTTBB    ",
        "  BBBBBTTTBBBBBBTBBB    ",
        "  BBBBBBBBBBTTBBBBBB    ",
        "   BBBBBBBBTTTTBBBB     ",
        "   BSBBBBBBTTTBBBBB     ",
        "    BBBBBBBBBBBBBB      ",
        "     BBBBBBBBBBBB       ",
        "      BBBBSSBBB         ",
    ])

    /// 太阳 — 金核 + 橙芒
    static let sun = PixelSprite(palette: pal, rows: [
        "        Y     Y    Y    ",
        "    Y    Y   Y    Y     ",
        "      Y   YYYYY  Y      ",
        "   Y    YYOOOOOYY    Y  ",
        "      YYOOOOOOOOYY      ",
        "  YY  YOOOOOOOOOOY  YY  ",
        "     YOOOOOOOOOOOOY     ",
        " Y   YOOOOOOOOOOOOY   Y ",
        "     YOOOOOOOOOOOOY     ",
        "  YY  YOOOOOOOOOOY  YY  ",
        "      YYOOOOOOOOYY      ",
        "   Y    YYOOOOOYY    Y  ",
        "      Y   YYYYY  Y      ",
        "    Y    Y   Y    Y     ",
        "        Y     Y    Y    ",
    ])

    // —— LIBRARY（名著 / 标志物）——

    /// 哈姆雷特 — 骷髅（Alas poor Yorick）
    static let hamlet = PixelSprite(palette: pal, rows: [
        "        WWWWWW          ",
        "      WWWWWWWWWW        ",
        "     WWWWWWWWWWWW       ",
        "    WWWWWWWWWWWWWW      ",
        "    WWKKWWWWWKKWW       ",
        "    WWKKWWWWWKKWW       ",
        "    WWWWWWKWWWWWW       ",
        "     WWWWKKKWWWWW       ",
        "      WWWWWWWWWW        ",
        "       WKWKWKWK         ",
        "       WKWKWKWK         ",
        "        WWWWWW          ",
    ])

    /// 了不起的盖茨比 — 香槟杯
    static let gatsby = PixelSprite(palette: pal, rows: [
        "      Y        Y       ",
        "       Y      Y        ",
        "        YYYYYY         ",
        "        YOOOOY         ",
        "        YOOOOY         ",
        "         YOOY          ",
        "         YOOY          ",
        "          YY           ",
        "          YY           ",
        "          YY           ",
        "       YYYYYYYY        ",
        "       YYYYYYYY        ",
    ])

    /// 哈利·波特 — 圆眼镜 + 闪电（神似不照搬）
    static let harryPotter = PixelSprite(palette: pal, rows: [
        "                        ",
        "            Y           ",
        "           Y            ",
        "          YY            ",
        "         Y              ",
        "   KKKKK    KKKKK       ",
        "  K     K  K     K      ",
        "  K  WW K  K WW  K      ",
        "  K  WW KKKK WW  K      ",
        "  K     K  K     K      ",
        "   KKKKK    KKKKK       ",
    ])

    /// 战争与和平 — 厚书（红封 + 金带 + 厚书页）
    static let warAndPeace = PixelSprite(palette: pal, rows: [
        "      rrrrrrrrrr        ",
        "     rrrrrrrrrrrr       ",
        "    rrrrrrrrrrrrr       ",
        "    rYYYYYYYYYYrW       ",
        "    rrrrrrrrrrrrL       ",
        "    rWWWWWWWWWWrW       ",
        "    rLLLLLLLLLLrL       ",
        "    rWWWWWWWWWWrW       ",
        "    rLLLLLLLLLLrL       ",
        "    rWWWWWWWWWWrW       ",
        "    rLLLLLLLLLLrL       ",
        "    rrrrrrrrrrrrW       ",
        "     LLLLLLLLLLL        ",
    ])

    /// 红楼梦 — 通灵宝玉（青玉坠 + 红绦，zh 书目）
    static let hongloumeng = PixelSprite(palette: pal, rows: [
        "          RR            ",
        "          RR            ",
        "        TTTTTT          ",
        "      TTTTTTTTTT        ",
        "     TTWWTTTTTTTT       ",
        "    TTWWTTTTTTTTTT      ",
        "    TTWTTTTTKKTTTT      ",
        "    TTTTTTTTKKTTTT      ",
        "    TTTTTTTTTTTTTT      ",
        "     TTTTTTTTTTTT       ",
        "      TTTTTTTTTT        ",
        "        TTTTTT          ",
        "          RR            ",
        "         RRRR           ",
        "         RRRR           ",
        "          RR            ",
    ])

    /// 源氏物語 — 檜扇（紫扇面 + 金饰，ja 书目；紫呼应紫式部）
    static let genji = PixelSprite(palette: pal, rows: [
        "   PPPPPPPPPPPPPPPP     ",
        "  PPYPPPYPPPPYPPPYPP    ",
        "  PPPPPPPPPPPPPPPPPP    ",
        "   PPPYPPPYPPPYPPPP     ",
        "    PPPPPPPPPPPPPP      ",
        "     PPPYPPPYPPPP       ",
        "      PPPPPPPPPP        ",
        "       PPPYPPPP         ",
        "        PPPPPP          ",
        "         PPPP           ",
        "          PP            ",
        "          KK            ",
        "          KK            ",
    ])

    /// 圣经 — 黑书 + 金十字
    static let bible = PixelSprite(palette: pal, rows: [
        "    KKKKKKKKKKKK        ",
        "   KKKKKKKKKKKKKK       ",
        "   KKKKKYYYYKKKKK       ",
        "   KKKKKKYYKKKKKK       ",
        "   KKKYYYYYYYYKKK       ",
        "   KKKKKKYYKKKKKK       ",
        "   KKKKKKYYKKKKKK       ",
        "   KKKKKKKKKKKKKK       ",
        "   KKKKKKKKKKKKKK       ",
        "   KKKKKKKKKKKKKK       ",
        "   WWWWWWWWWWWWWW       ",
        "   LLLLLLLLLLLLLL       ",
    ])
}
