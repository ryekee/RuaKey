import SwiftUI

struct ScaleRef { let sprite: PixelSprite; let label: String; let value: Double }

/// TEMPO：自然界节拍（次/分）。Peak KPM 标在这上面。
let tempoRefs: [ScaleRef] = [
    ScaleRef(sprite: RecordSprite.heart,       label: String(localized: "Resting heartbeat"), value: 70),
    ScaleRef(sprite: RecordSprite.horse,       label: String(localized: "Galloping horse"),   value: 150),
    ScaleRef(sprite: RecordSprite.cheetah,     label: String(localized: "Cheetah stride"),    value: 210),
    ScaleRef(sprite: RecordSprite.sprinter,    label: String(localized: "Sprinter cadence"),  value: 270),
    ScaleRef(sprite: RecordSprite.hummingbird, label: String(localized: "Hummingbird wing"),  value: 3_000),
    ScaleRef(sprite: RecordSprite.bee,         label: String(localized: "Honeybee wing"),     value: 13_800),
    ScaleRef(sprite: RecordSprite.mosquito,    label: String(localized: "Mosquito wing"),     value: 36_000),
]

/// MILEAGE：地标（米）。手指行程 + 划屏距离标在这上面。
let mileageRefs: [ScaleRef] = [
    ScaleRef(sprite: RecordSprite.giraffe,  label: String(localized: "Giraffe"),          value: 5.5),
    ScaleRef(sprite: RecordSprite.burj,     label: String(localized: "Burj Khalifa"),     value: 828),
    ScaleRef(sprite: RecordSprite.everest,  label: String(localized: "Everest"),          value: 8_849),
    ScaleRef(sprite: RecordSprite.marathon, label: String(localized: "Marathon"),         value: 42_195),
    ScaleRef(sprite: RecordSprite.earth,    label: String(localized: "Around the Earth"), value: 40_075_000),
    ScaleRef(sprite: RecordSprite.moon,     label: String(localized: "To the Moon"),      value: 384_400_000),
    ScaleRef(sprite: RecordSprite.sun,      label: String(localized: "To the Sun"),       value: 149_600_000_000),
]

/// 估算累计词数（英文口径）：按 fingerprint scheme 选每词键数。Dashboard/Records 统一经 libraryScale 取用。
func estimatedWords(lifetimeTotal: Int, fingerprint fp: FingerprintStats) -> Int {
    let perWord: [FPScheme: Double] = [.en: 5.0, .qp: 5.0, .xh: 3.0, .ms: 3.0, .wb: 3.5]
    let best: FPScheme = fp.lifetimeKeystrokes > 0
        ? (FPScheme.allCases.max {
            FingerprintReference.match(userPercent: fp.letterPercent, scheme: $0)
            < FingerprintReference.match(userPercent: fp.letterPercent, scheme: $1) } ?? .en)
        : .en
    return Int(Double(lifetimeTotal) / (perWord[best] ?? 5.0))
}

/// 内容语言。CJK 语言下 Records 的 WORDS 指标切成「字数」口径（unit 字/文字 + 本语言书目参照）。
enum RecordLanguage {
    case en, zhHans, zhHant, ja

    /// `Bundle.main.preferredLocalizations.first` → RecordLanguage（纯映射，拆出来便于测试）。
    static func resolve(_ localization: String?) -> RecordLanguage {
        switch localization {
        case "zh-Hans": return .zhHans
        case "zh-Hant": return .zhHant
        case "ja":      return .ja
        default:        return .en
        }
    }
}

/// 估算累计「字数」（CJK 口径）：纯字母区按键数量 ÷ 每字上屏键数。镜像 `estimatedWords` 的
/// scheme 机制——中文按 fingerprint letterPercent 匹配最相似输入法；日文用固定 romaji 比值
/// （`FingerprintReference` 没有 romaji 参照分布，画像区分不了日文输入，不为此造分类器）。
/// 每字键数只数**字母区**（letterKeys = `DailySummary.letters` 累计；候选翻页/选字用的
/// 空格、数字键天然不在 letter 类里，不用扣）：
/// - 双拼（.xh 小鹤 / .ms 微软）：2.0 —— 双拼编码结构固定「声母 1 键 + 韵母 1 键」，每字恰 2 键。
/// - 全拼（.qp）：3.0 —— 频率加权的无声调拼音平均码长 ≈2.98（吴军《数学之美》输入法一章的
///   通引数字；与 FingerprintReference 的 Jun Da 无声调音节语料同口径）。不计简拼缩写，取全拼保守值。
/// - 五笔86（.wb）：2.6 —— 单字全码 4 码、高频字走一/二级简码 1–2 码，常用文本加权后的通行估算。
/// - 英文画像（.en）：1.0 —— 字母直接上屏，1 键 = 1 字符；中文 UI 下若画像贴英文打字，
///   「字数」退化为上屏字符数，仍与书目字数同量纲。
/// - 日文（romaji，固定 2.2）：ローマ字入力 ≈1.7 打鍵/かな（NICOLA 打鍵数比較等かな入力系
///   统计通引值）×漢字かな混じり文 ≈1.3 かな読み/表記字（≈30% 漢字×2かな + 70% かな×1）≈ 2.2。
func estimatedCJKChars(letterKeys: Int, language: RecordLanguage, fingerprint fp: FingerprintStats) -> Int {
    guard letterKeys > 0 else { return 0 }
    let keysPerChar: Double
    switch language {
    case .en:
        return 0                          // 非 CJK 语言不走字数口径
    case .ja:
        keysPerChar = 2.2
    case .zhHans, .zhHant:
        let perChar: [FPScheme: Double] = [.en: 1.0, .qp: 3.0, .xh: 2.0, .ms: 2.0, .wb: 2.6]
        // 无画像数据时默认双拼基准（2 键/字）——比 en 的 5 键/词更贴中文 UI 用户的期望口径。
        let best: FPScheme = fp.lifetimeKeystrokes > 0
            ? (FPScheme.allCases.max {
                FingerprintReference.match(userPercent: fp.letterPercent, scheme: $0)
                < FingerprintReference.match(userPercent: fp.letterPercent, scheme: $1) } ?? .xh)
            : .xh
        keysPerChar = perChar[best] ?? 2.0
    }
    // rounded():2.2 这类比值二进制不可精确表示,截断会把 1000.0 掉成 999(估算值取最近整数更对)。
    return Int((Double(letterKeys) / keysPerChar).rounded())
}

struct LibraryScale {
    let unit: String                                    // "words"（en）；「字」（zh）/「文字」（ja）
    let amount: @MainActor (AppState) -> Double          // en: estimatedWords；CJK: estimatedCJKChars
    let works: [ScaleRef]                               // 各语言各自书单
}

/// 各语言的「著作字数」参照。英文口径（词数 + 英文书单）保持原样不动。
/// CJK 书单和英文一样做**从小到大的阶梯**——没有小档位时 place() 永远落在「x% OF」分支，
/// 记录读起来像「38% 红楼梦」；有了小档位，绝大多数用户都显示「≈ N×」。
/// CJK 书目字数依据（字数口径 = 正文字符量级，来源为常被引用的通行统计）：
/// - 道德经：通行本「五千言」（王弼本常引 5,162 字）→ 5_000。
/// - 论语：常引约 1.6 万字（15,900 余）→ 16_000。
/// - 围城：通行约 25 万字 → 250_000。
/// - 三国演义：通行约 64 万字 → 640_000。
/// - 红楼梦：通行程高系 120 回本约 73 万字（常引精确统计 731,017，见维基百科/逸庐数字化红楼）→ 730_000。
///   繁中《紅樓夢》同一部书、同一字数口径。
/// - 羅生門：約 8 千字（青空文庫本文量級）→ 8_000。
/// - 坊っちゃん：約 9 万字 → 90_000。
/// - こころ：約 17 万字 → 170_000。
/// - 吾輩は猫である：約 30 万字 → 300_000。
/// - 源氏物語：全 54 帖約 100 万文字（日文维基百科「約100万文字・22万文節」，写本间有出入）→ 1_000_000。
func libraryScale(for lang: RecordLanguage) -> LibraryScale {
    switch lang {
    case .en:
        return LibraryScale(
            unit: String(localized: "words"),
            amount: { Double(estimatedWords(lifetimeTotal: $0.lifetimeTotal, fingerprint: $0.fingerprint)) },
            works: [
                ScaleRef(sprite: RecordSprite.hamlet,       label: String(localized: "Hamlet"),           value: 30_000),
                ScaleRef(sprite: RecordSprite.gatsby,       label: String(localized: "The Great Gatsby"), value: 47_000),
                ScaleRef(sprite: RecordSprite.harryPotter,  label: String(localized: "Harry Potter 1"),   value: 77_000),
                ScaleRef(sprite: RecordSprite.warAndPeace,  label: String(localized: "War and Peace"),    value: 587_000),
                ScaleRef(sprite: RecordSprite.bible,        label: String(localized: "The Bible (KJV)"),  value: 783_000),
            ])
    case .zhHans, .zhHant:
        return LibraryScale(
            unit: String(localized: "characters"),
            amount: { Double(estimatedCJKChars(letterKeys: $0.lifetimeLetters, language: lang, fingerprint: $0.fingerprint)) },
            works: [
                // ponytail: sprite 全仓零渲染调用点，新书目先用 placeholder，等 SpriteStack 真上屏再画。
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Tao Te Ching"),                    value: 5_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "The Analects"),                   value: 16_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Fortress Besieged"),              value: 250_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Romance of the Three Kingdoms"),  value: 640_000),
                ScaleRef(sprite: RecordSprite.hongloumeng, label: String(localized: "Dream of the Red Chamber"),       value: 730_000),
            ])
    case .ja:
        return LibraryScale(
            unit: String(localized: "characters"),
            amount: { Double(estimatedCJKChars(letterKeys: $0.lifetimeLetters, language: .ja, fingerprint: $0.fingerprint)) },
            works: [
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Rashomon"),          value: 8_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Botchan"),           value: 90_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "Kokoro"),            value: 170_000),
                ScaleRef(sprite: RecordSprite.placeholder, label: String(localized: "I Am a Cat"),        value: 300_000),
                ScaleRef(sprite: RecordSprite.genji,       label: String(localized: "The Tale of Genji"), value: 1_000_000),
            ])
    }
}

/// 当前内容语言 = 本次启动实际生效的 UI 语言（appLanguage 落 AppleLanguages、重启生效，
/// 见 AppState.applyLanguageOverride）——启动后不变，取一次即可。
let currentRecordLanguage: RecordLanguage = .resolve(Bundle.main.preferredLocalizations.first)

/// IN PERSPECTIVE 的占位图形：按参照 label 取一个近似 SF Symbol。
/// 正式的 19 个矢量 SVG（`design/records-imagery/`）到位后，这里整体换成 SVG。
/// ⚠️ 这里的 case 是**英文原文匹配键**，不是 UI 文案——ScaleRef.label 已走 `String(localized:)`，
/// 非英文 locale 下直接传 `ref.label` 会匹配不上落到 default（当前全仓无调用点，换 SVG 时留意）。
// ponytail: SF Symbols 凑不齐「成套」，只作占位；别在这上面雕花。
func recordSymbol(_ label: String) -> String {
    switch label {
    // SPEED
    case "Resting heartbeat": return "heart.fill"
    case "Galloping horse":   return "figure.equestrian.sports"
    case "Cheetah stride":    return "hare.fill"
    case "Sprinter cadence":  return "figure.run"
    case "Hummingbird wing":  return "bird.fill"
    case "Honeybee wing":     return "ladybug.fill"
    case "Mosquito wing":     return "ant.fill"
    // DISTANCE
    case "Giraffe":           return "pawprint.fill"
    case "Burj Khalifa":      return "building.2.fill"
    case "Everest":           return "mountain.2.fill"
    case "Marathon":          return "flag.checkered"
    case "Around the Earth":  return "globe.americas.fill"
    case "To the Moon":       return "moon.fill"
    case "To the Sun":        return "sun.max.fill"
    // LIBRARY
    case "Hamlet":            return "theatermasks.fill"
    case "The Great Gatsby":  return "wineglass.fill"
    case "Harry Potter 1":    return "eyeglasses"
    case "War and Peace":     return "book.closed.fill"
    case "The Bible (KJV)":   return "book.closed.fill"
    case "Tao Te Ching", "The Analects", "Fortress Besieged",
         "Romance of the Three Kingdoms", "Dream of the Red Chamber": return "book.closed.fill"
    case "Rashomon", "Botchan", "Kokoro", "I Am a Cat",
         "The Tale of Genji": return "book.closed.fill"
    default:                  return "circle.fill"
    }
}

struct Placement {
    let below: ScaleRef?; let ratioBelow: Double?     // 「× below」：value / below.value
    let above: ScaleRef?; let progressAbove: Double?  // 「to above」：value / above.value（0...1）
}

/// refs 需按 value 升序。两端 nil 安全。
func place(value: Double, in refs: [ScaleRef]) -> Placement {
    let sorted = refs.sorted { $0.value < $1.value }
    let below = sorted.last { $0.value <= value }
    let above = sorted.first { $0.value > value }
    return Placement(
        below: below, ratioBelow: below.map { value / $0.value },
        above: above, progressAbove: above.map { value / $0.value })
}

#if DEBUG
enum RecordPlaceSelfCheck {
    static func run() {
        // 比 value 不比 label —— label 已本地化(String(localized:)),非英文 locale 下比字面量会误报。
        let refs = mileageRefs
        let mid = place(value: 20_000, in: refs)         // Everest(8849) < 20000 < Marathon(42195)
        assert(mid.below?.value == 8_849 && (mid.ratioBelow ?? 0) > 2)
        assert(mid.above?.value == 42_195 && (mid.progressAbove ?? 0) < 1)
        let low = place(value: 1, in: refs)              // < Giraffe(5.5)
        assert(low.below == nil && low.above?.value == 5.5)
        let high = place(value: 2e11, in: refs)          // > Sun
        assert(high.above == nil && high.below?.value == 149_600_000_000)
    }
}
#endif
