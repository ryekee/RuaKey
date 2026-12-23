import Foundation

// MARK: - Model (mirrors Resources/WhatsNew.json)

/// 一条本地化 notes —— 四语。缺失语言回落 en（与全 app i18n 回落一致）。
struct WhatsNewLine: Codable {
    let en: String
    let zhHans: String?
    let zhHant: String?
    let ja: String?

    enum CodingKeys: String, CodingKey {
        case en
        case zhHans = "zh-Hans"
        case zhHant = "zh-Hant"
        case ja
    }

    /// 按 appLanguage 码取文案，缺失回落 en。
    func text(for lang: String) -> String {
        switch lang {
        case "zh-Hans": return zhHans ?? en
        case "zh-Hant": return zhHant ?? en
        case "ja":      return ja ?? en
        default:        return en   // "en" / "system" / 未知 → en
        }
    }
}

/// kind 存字符串（不用 enum）：未知 kind 忽略、不让整份 decode 抛错（前向兼容）。
struct WhatsNewSection: Codable {
    let kind: String            // "new" | "improved" | "fixed"
    let items: [WhatsNewLine]
}

struct WhatsNewVersion: Codable {
    let version: String         // 展示用版本号（药丸）
    let build: Int              // CFBundleVersion 整数 —— 排序/比对唯一权威键
    let sections: [WhatsNewSection]
}

struct WhatsNewFile: Codable {
    let versions: [WhatsNewVersion]
}

// MARK: - Pure logic

enum WhatsNew {
    /// 读打包的 JSON。任何失败返回 []（绝不崩）。
    static func load(bundle: Bundle = .main) -> [WhatsNewVersion] {
        guard let url = bundle.url(forResource: "WhatsNew", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(WhatsNewFile.self, from: data)
        else { return [] }
        return file.versions
    }

    /// `low < build <= high` 的版本，build 降序（最新在前）。
    static func versions(in versions: [WhatsNewVersion], after low: Int, upTo high: Int) -> [WhatsNewVersion] {
        versions.filter { $0.build > low && $0.build <= high }
                .sorted { $0.build > $1.build }
    }

    /// 跨版本按 kind 归并，固定 New→Improved→Fixed 序，空段省略。
    /// versions 传进来即降序 → 每个 kind 内最新版本的条目在前。
    static func mergeByKind(_ versions: [WhatsNewVersion]) -> [(kind: String, lines: [WhatsNewLine])] {
        let order = ["new", "improved", "fixed"]
        return order.compactMap { kind in
            let lines = versions.flatMap { v in
                v.sections.filter { $0.kind == kind }.flatMap { $0.items }
            }
            return lines.isEmpty ? nil : (kind, lines)
        }
    }

    enum Trigger: Equatable {
        case show(fromBuild: Int, toBuild: Int)   // 弹面板
        case advance(toBuild: Int)                // 只推进水位线、不弹（首装 / 升级但无 notes）
        case none                                 // 什么都不做
    }

    /// 决定启动时怎么处理。lastShown=nil → 首次启动。
    static func decide(lastShown: Int?, current: Int, hasContentInRange: Bool) -> Trigger {
        guard let last = lastShown else { return .advance(toBuild: current) }   // 首装：静默基线
        guard current > last else { return .none }                             // 未升级
        return hasContentInRange ? .show(fromBuild: last, toBuild: current)
                                 : .advance(toBuild: current)                   // 升级但无 notes
    }
}

#if DEBUG
enum WhatsNewSelfCheck {
    static func run() {
        // 语言回落
        let line = WhatsNewLine(en: "E", zhHans: nil, zhHant: "T", ja: "J")
        assert(line.text(for: "zh-Hans") == "E", "WhatsNew: 缺 zh-Hans 应回落 en")
        assert(line.text(for: "zh-Hant") == "T", "WhatsNew: 有 zh-Hant 应取之")
        assert(line.text(for: "system") == "E", "WhatsNew: 未知语言 → en")

        // 触发决策
        assert(WhatsNew.decide(lastShown: nil, current: 34, hasContentInRange: true) == .advance(toBuild: 34),
               "WhatsNew: 首装必须静默基线")
        assert(WhatsNew.decide(lastShown: 30, current: 34, hasContentInRange: true) == .show(fromBuild: 30, toBuild: 34),
               "WhatsNew: 升级且有 notes 必须弹")
        assert(WhatsNew.decide(lastShown: 34, current: 34, hasContentInRange: true) == .none,
               "WhatsNew: 同 build 不动")
        assert(WhatsNew.decide(lastShown: 30, current: 34, hasContentInRange: false) == .advance(toBuild: 34),
               "WhatsNew: 升级但无 notes 静默推进")

        // 区间聚合
        let vs = [
            WhatsNewVersion(version: "0.6.6", build: 34, sections: [WhatsNewSection(kind: "new", items: [line])]),
            WhatsNewVersion(version: "0.6.5", build: 33, sections: [WhatsNewSection(kind: "fixed", items: [line])]),
            WhatsNewVersion(version: "0.6.4", build: 32, sections: []),
        ]
        assert(WhatsNew.versions(in: vs, after: 32, upTo: 34).map(\.build) == [34, 33],
               "WhatsNew: (32,34] 应为 [34,33] 降序")
        assert(WhatsNew.mergeByKind(WhatsNew.versions(in: vs, after: 32, upTo: 34)).map(\.kind) == ["new", "fixed"],
               "WhatsNew: 归并保 new→fixed 序、省略空 improved")
    }
}
#endif
