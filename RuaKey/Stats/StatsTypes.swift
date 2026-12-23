// 统计层的共享派生类型(从 StatsQueries.swift 机械拆出,行为零变化)。
import Foundation

/// Delete Rate 的统计口径。`backspaceOnly` = 只数退格键 `⌫`;`allDeletes` = `⌫` + forward-delete
/// 键 `⌦`(`fn+delete`)。**不含 Ctrl+D**——它在终端/浏览器语义不同,计进去会高估。
enum DeleteRateMode: String, CaseIterable, Identifiable, Sendable {
    case backspaceOnly
    case allDeletes
    var id: String { rawValue }
}

struct DailyTotals: Equatable, Sendable {
    var total: Int = 0
    var backspaces: Int = 0
    var modifiers: Int = 0
    var letters: Int = 0
    var digits: Int = 0
    var space: Int = 0
    var other: Int = 0

    var effective: Int { max(0, total - backspaces - modifiers) }

    /// 当前口径下的"删除"计数 / 占比。`forwardDeletes` 由调用方从 `DailySummary.forwardDeletes` 提供
    /// (桶里没有这个量)。口径公式只此一处。
    func deleteCount(forwardDeletes: Int, mode: DeleteRateMode) -> Int {
        backspaces + (mode == .allDeletes ? forwardDeletes : 0)
    }
    func deleteRate(forwardDeletes: Int, mode: DeleteRateMode) -> Double {
        total > 0 ? Double(deleteCount(forwardDeletes: forwardDeletes, mode: mode)) / Double(total) : 0
    }
}

/// Dashboard ▸ Records 的"历史成就"读数(全部按天聚合派生,Sendable 进 DaySnapshot)。
struct PeakKPMRecord: Equatable, Sendable { let kpm: Int; let day: Date }
struct DeleteRateRecord: Equatable, Sendable { let rate: Double; let day: Date }
struct TopKeyboardRecord: Equatable, Sendable { let name: String; let total: Int; var transport: String = "" }
struct TopAppRecord: Equatable, Sendable { let bundleID: String; let displayName: String; let keystrokes: Int }

/// 周/月/年 top-N（Records 页 ALL-TIME 组）。day = 周一起始 / 月首 / 年首，count = 该周期总击键。
struct PeriodRecords: Equatable, Sendable {
    var weeks: [DailyCount] = []
    var months: [DailyCount] = []
    var years: [DailyCount] = []
}

/// ActivityBucket 一次扫的结果：单日 active/idle 峰值（秒）+ 全历史累计（秒）。
struct ActivitySummary: Equatable, Sendable {
    var peakActive: DailyCount? = nil
    var peakIdle: DailyCount? = nil
    var lifetimeActive: Int = 0
    var lifetimeIdle: Int = 0
}

/// TOP SCREEN：某块显示器的历史累计点击。name 由 AppState 用 DisplayNameStore 补（UI 层）。
struct TopScreenRecord: Equatable, Sendable { let name: String; let clicks: Int }

/// 某个记录日用了哪些键盘 / app（TOP BY DAY 卡 hover 用）。
struct DayContext: Equatable, Sendable {
    struct KbUse: Equatable, Sendable { let name: String; let transport: String; let keys: Int }
    struct AppUse: Equatable, Sendable { let name: String; let keys: Int }
    var keyboards: [KbUse] = []
    var apps: [AppUse] = []
}

struct KeyboardBreakdown: Identifiable, Equatable, Sendable {
    let id: String           // canonical ID: raw deviceKey 或 identity:<identityID>
    var displayName: String
    var transport: String
    var keystrokes: Int
    var share: Double
}

/// Keyboards tab 的 per-device 打字画像(窗口聚合):活跃时均速 / 峰值 / 删除占比。
struct DeviceTypingProfile: Identifiable, Equatable, Sendable {
    let id: String            // canonical ID: raw deviceKey 或 identity:<identityID>
    var avgKPM: Int           // 活跃时均速(滚动 KPM 在活跃 5s 桶上的均值)
    var peakKPM: Int          // 窗口内峰值 KPM
    var deleteRate: Double    // 删除占比 0…1(随 deleteRateMode:只 ⌫ 或 ⌫+⌦)
    var total: Int            // 窗口内击键总数(判空用)
}

struct ComboTop: Identifiable, Equatable, Sendable {
    let id: String           // modifiers + baseKey
    var modifiers: String
    var baseKey: String
    var count: Int
    var label: String { modifiers + baseKey }
}

struct SpeedPoint: Identifiable, Equatable, Sendable {
    let id: Date
    var time: Date { id }
    var kpm: Int             // keystrokes per minute
}

/// 「KPM 随时间」双轨数据：实线 sustained(平滑持续速度 keys/min, 等距 5s, 含 0 谷) +
/// 虚线 burst(= liveCaliberSeries, 断空段)。纯派生 5s 桶，无新存储面。
struct KPMActivityPoint: Equatable, Sendable {
    let t: Date            // 5s 网格时刻
    let sustained: Int     // 平滑持续速度 keys/min
}
struct KPMActivitySeries: Equatable, Sendable {
    let sustained: [KPMActivityPoint]
    let burst: [SpeedPoint]
    /// Mean over typing time including brief pauses, computed before smoothing.
    let activeKPM: Int
    static let empty = KPMActivitySeries(sustained: [], burst: [], activeKPM: 0)
}

/// 单日「per-app × 时间」堆叠时间线的图例项（一个命名 app）。
struct AppTimelineLegend: Identifiable, Sendable, Equatable {
    let id: String          // bundleID
    let displayName: String
    let dayTotal: Int       // 当天该 app 的总击键（图例数字）
}

/// 一个时间桶：下→上各 band 的击键数 + 总计。
struct AppTimelineBucket: Identifiable, Sendable, Equatable {
    let id: Date            // 桶起点（对齐到 bucketMinutes 边界）
    var start: Date { id }
    let segments: [Int]     // [topApp0, topApp1, …, (Other 若存在)]，长度 = apps.count + (hasOther ? 1 : 0)
    let total: Int          // = segments 之和；即顶边高度
}

/// Dashboard「Activity by App」图的单日数据。
struct AppTimelineSeries: Sendable, Equatable {
    let apps: [AppTimelineLegend]    // 当天 top-N（最多 3），按击键降序；颜色按序固定
    let hasOther: Bool               // 是否存在并入 Other 的 app
    let buckets: [AppTimelineBucket] // 仅活跃区间、按时间升序；可能为空
    static let empty = AppTimelineSeries(apps: [], hasOther: false, buckets: [])
}

/// 通用「按日」汇总：T1.2 / T1.3 / T1.5 / T1.6 / T1.7 共享。
/// `day` 始终是 `startOfDay`（local time）；`count` 为该日总击键数。
struct DailyCount: Identifiable, Equatable, Sendable {
    let day: Date
    let count: Int
    var isExperienced: Bool = true
    var id: Date { day }
}

/// 单个按键的按天聚合计数。用于键盘热力图与「最常按的键」之类的派生统计。
/// `usagePage` + `usage` 是 HID 编码（page 0x07 = 字母键盘，0x0C = Consumer 音量/媒体）。
struct KeyCount: Identifiable, Equatable, Sendable {
    let usagePage: UInt32
    let usage: UInt32
    let count: Int
    var id: UInt64 { (UInt64(usagePage) << 32) | UInt64(usage) }
}

/// Per-app 一天的击键 / 左键 / 前台时间汇总。bundleID 是 key。
struct AppShare: Identifiable, Equatable, Sendable {
    let id: String           // bundleID
    var bundleID: String { id }
    var displayName: String
    var keystrokes: Int
    var leftClicks: Int
    var foregroundSeconds: Int

    /// 在 top-N 列表里占总和的比例（视图层算）。
    var foregroundTime: TimeInterval { TimeInterval(foregroundSeconds) }
}

/// 峰值窗口内的一个 app（bundleID 用来取图标，name 用来展示）。
struct PeakApp: Identifiable, Equatable, Sendable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

/// Peak KPM 达成时刻 + 那一刻在打字的 app。见 `StatsQueries.peakMoment`。
struct PeakMoment: Equatable, Sendable {
    let kpm: Int
    let time: Date          // 峰值滚动窗口结束时刻 = 「那一刻」
    let apps: [PeakApp]     // 该窗口内击键最多的 app（最多 3 个）
}

// MARK: - Balance(打字 vs 点按模式)

/// 一个 5s 槽的输入模式:只键盘 / 只鼠标(点击+滚动)/ 两者都有。
enum ModeKind: Int, Equatable, Sendable { case typing, pointing, mixed }

/// 当日时间线上一段连续同模式区间(相邻同类 5s 槽已合并)。
struct ModeSegment: Equatable, Sendable {
    let start: Date
    let end: Date
    let kind: ModeKind
}

/// 一天的「打字 vs 点按」分类结果:三类活跃秒数 + 合并后的时间线段。
/// 度量口径 = **活跃时间占比**(逐 5s 槽判定),免疫「打字事件密度天然远高于点击」的计数偏差。
struct ModeDay: Equatable, Sendable {
    var typingSeconds: Int = 0
    var pointingSeconds: Int = 0
    var mixedSeconds: Int = 0
    var segments: [ModeSegment] = []
    var activeSeconds: Int { typingSeconds + pointingSeconds + mixedSeconds }
    static let empty = ModeDay()
}

/// 趋势图的一天(读 `DailyModeSummary`;今天由现算值替换)。
struct ModeTrendDay: Identifiable, Equatable, Sendable {
    let day: Date
    let typingSeconds: Int
    let pointingSeconds: Int
    let mixedSeconds: Int
    var activeSeconds: Int { typingSeconds + pointingSeconds + mixedSeconds }
    var id: Date { day }
}

/// per-app 输入指纹的一行(击键 vs 左键点击,`AppDailySummary` 窗口聚合;该表无滚动数据)。
struct ModeAppRow: Identifiable, Equatable, Sendable {
    let id: String           // bundleID
    let displayName: String
    let keystrokes: Int
    let leftClicks: Int
}

/// 鼠标点击热力图的一个格子（所有 button 已合并）。`displayKey` = 落在哪块屏，
/// `gridX/gridY` 是**该屏内** `MouseHeatmapGrid` 网格的索引；视图层按 displayKey 分组、
/// 用 `DisplayInfo` 还原排布、用 `count` 算强度。
struct ClickCell: Identifiable, Equatable, Sendable {
    let displayKey: String
    let gridX: Int
    let gridY: Int
    var count: Int
    var id: String { "\(displayKey)|\(gridY)|\(gridX)" }
}

/// Keep a separate array per display. A five-second flush only copies arrays
/// for displays that changed, even when Canvas still holds the previous snapshot.
struct ClickHeatmap: Sendable {
    struct Screen: Sendable {
        private struct Position: Hashable {
            let x: Int
            let y: Int
        }

        private var indices: [Position: Int] = [:]
        private(set) var cells: [ClickCell] = []

        fileprivate mutating func add(_ cell: ClickCell) {
            let position = Position(x: cell.gridX, y: cell.gridY)
            if let index = indices[position] {
                cells[index].count += cell.count
            } else {
                indices[position] = cells.count
                cells.append(cell)
            }
        }
    }

    private(set) var screens: [String: Screen] = [:]

    init(_ cells: [ClickCell] = []) {
        add(cells)
    }

    mutating func add(_ cells: [ClickCell]) {
        for cell in cells {
            screens[cell.displayKey, default: Screen()].add(cell)
        }
    }
}

/// 键盘热力图的时间范围。Today 跟随 `selectedDate`；其余三档总是 ending at `.now`。
/// 全局时间范围(Day/Week/Month/All)。驱动 Heatmap / Mouse / Apps / Keyboards 四个 tab
/// 的窗口聚合(Dashboard 例外,固定按天)。week=自然周(周日–周六)、month=自然月(1号–月末)。
enum ViewRange: String, CaseIterable, Identifiable, Equatable, Sendable {
    case day, week, biweek, month, all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day:    return "Day"
        case .week:   return "Week"
        case .biweek: return "Bi-week"
        case .month:  return "Month"
        case .all:    return "All"
        }
    }

    /// `[start, end)` 半开窗口。week/month 取「锚点所在的自然周/月」;biweek = 锚点所在自然周 + 前一周
    /// (14 天,end 为该周次周日);all = 全历史(distantPast..distantFuture,查询层据此走无下界路径)。
    /// 自然周强制周日为起点,不随 locale。
    func window(anchor: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        var cal = calendar
        cal.firstWeekday = 1                       // 周日 = 周起点(自然周 周日–周六)
        let dayStart = cal.startOfDay(for: anchor)
        switch self {
        case .day:
            return (dayStart, cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart)
        case .week:
            let start = cal.dateInterval(of: .weekOfYear, for: dayStart)?.start ?? dayStart
            return (start, cal.date(byAdding: .day, value: 7, to: start) ?? start)
        case .biweek:
            let weekStart = cal.dateInterval(of: .weekOfYear, for: dayStart)?.start ?? dayStart
            let start = cal.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart
            return (start, cal.date(byAdding: .day, value: 14, to: start) ?? start)
        case .month:
            let start = cal.dateInterval(of: .month, for: dayStart)?.start ?? dayStart
            return (start, cal.date(byAdding: .month, value: 1, to: start) ?? start)
        case .all:
            return (.distantPast, .distantFuture)
        }
    }

    /// 把锚点移动 ±1 个 range 单位(天/周/2 周/月);all 不移动。用于顶部 ◀▶ 步进。
    func step(_ anchor: Date, by direction: Int, calendar: Calendar = .current) -> Date {
        let cal = calendar
        switch self {
        case .day:    return cal.date(byAdding: .day, value: direction, to: anchor) ?? anchor
        case .week:   return cal.date(byAdding: .weekOfYear, value: direction, to: anchor) ?? anchor
        case .biweek: return cal.date(byAdding: .day, value: direction * 14, to: anchor) ?? anchor
        case .month:  return cal.date(byAdding: .month, value: direction, to: anchor) ?? anchor
        case .all:    return anchor
        }
    }
}
