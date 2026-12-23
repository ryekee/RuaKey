import Foundation

/// HUD 横排里的一个模块。顺序与显隐由 AppState 持久化；KPM 锁定常开、恒首位。
enum HUDModule: String, CaseIterable, Identifiable, Hashable {
    case kpm, activeKey, funny, odometer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .kpm:       return String(localized: "Live KPM")
        case .activeKey: return String(localized: "Active Key")
        case .funny:     return String(localized: "Funny")
        case .odometer:  return String(localized: "Odometer")
        }
    }

    /// 仅 KPM 锁定（不可隐藏、不可拖出首位）。
    var locked: Bool { self == .kpm }
}

/// Funny 模块播哪个动画。GIF 类走单循环 GIF(resourceName=`<name>.gif`);
/// `.shiba` 是精灵表帧动画,有活跃(跑动)/待机(坐趴)两态,走 ShibaPlayer(不用 resourceName)。
enum FunnyArt: String, CaseIterable, Identifiable, Hashable {
    // 声明顺序 = Settings 选单顺序（CaseIterable）。
    case shibaCream, shiba, cat, cat2, dog, psycho, heihei

    var id: String { rawValue }
    var resourceName: String { rawValue }   // GIF: "cat"→cat.gif；shiba: "shibaCream"→shibaCream.png
    var label: String {
        switch self {
        case .shibaCream: return String(localized: "Shiba Inu - WHT")
        case .shiba:      return String(localized: "Shiba Inu")
        case .cat:        return String(localized: "Cat")
        case .cat2:       return String(localized: "Cat 2")
        case .dog:        return String(localized: "Dog")
        case .psycho:     return String(localized: "Psycho")
        case .heihei:     return String(localized: "Heihei")
        }
    }

    /// 柴犬类（帧动画状态机，走 ShibaPlayer；其余是单循环 GIF）。
    var isShiba: Bool { self == .shiba || self == .shibaCream }
}
