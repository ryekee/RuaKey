import Foundation
import SwiftData

@Model
final class KeyboardRecord {
    @Attribute(.unique) var deviceKey: String
    var displayName: String
    var transport: String
    var vendorID: Int
    var productID: Int
    var serialNumber: String?
    var locationID: Int?
    var firstSeenAt: Date
    var lastSeenAt: Date

    init(
        deviceKey: String,
        displayName: String,
        transport: String,
        vendorID: Int,
        productID: Int,
        serialNumber: String? = nil,
        locationID: Int? = nil,
        firstSeenAt: Date = .now,
        lastSeenAt: Date = .now
    ) {
        self.deviceKey = deviceKey
        self.displayName = displayName
        self.transport = transport
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.locationID = locationID
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }
}

@Model
final class KeystrokeBucket {
    var dayID: UUID?
    var daySequence: Int64?
    var contextID: UUID?
    var resolutionSeconds: Double?
    var bucketEnd: Date?
    var assignmentQuality: String?

    // ingest 每 5s 按 (deviceKey, timestamp) 精确匹配 upsert,查询侧按 timestamp 范围扫——
    // 本表是最大的表(按 5s 桶线性增长),没有索引就是每次 flush 全表扫(macOS 15+ 才有 #Index)。
    #Index<KeystrokeBucket>([\.deviceKey, \.timestamp], [\.timestamp], [\.daySequence], [\.dayID], [\.daySequence, \.timestamp], [\.assignmentQuality])
    var deviceKey: String
    var timestamp: Date      // 桶起点:新鲜数据 = 5s 桶;超过保留窗口的老数据被维护上卷成 1h 桶
    var total: Int
    var backspaces: Int
    var modifiers: Int
    var letters: Int
    var digits: Int
    var space: Int
    var other: Int
    /// 本行聚合了多少个原始 5s 活跃桶。新写入恒 1;维护上卷(>90 天 → 小时桶,见
    /// `RuntimeStoreWriter.maintainTime` 分层保留)把同 (device, hour) 的行合并后 = 原行数之和。
    /// 消费方:`deviceTypingProfilesRange` 的活跃时长 = Σ activeSlots × 5s(口径不因粗化漂移);
    /// `liveCaliberSeries`/`kpmActivitySeries` 只吃 activeSlots == 1 的真 5s 行(小时行喂进
    /// EMA 会出荒谬速度;老日子的 peak 已冻结在 DailySummary.peakKPM,速度曲线让位)。
    /// 隐私:上卷只**减少**时序粒度(5s → 1h),类别/设备维度不变,仍是原数据的真子集。
    /// 默认 1 走 SwiftData 轻量迁移。
    var activeSlots: Int = 1

    init(deviceKey: String, timestamp: Date,
         total: Int, backspaces: Int, modifiers: Int,
         letters: Int, digits: Int, space: Int, other: Int,
         activeSlots: Int = 1) {
        self.deviceKey = deviceKey
        self.timestamp = timestamp
        self.total = total
        self.backspaces = backspaces
        self.modifiers = modifiers
        self.letters = letters
        self.digits = digits
        self.space = space
        self.other = other
        self.activeSlots = activeSlots
    }
}

/// 全设备聚合的「每日击键总数 + 分类」汇总。`KeystrokeBucket`(5s 桶)的按天上卷——
/// lifetime / 7d / 30d / daily history / yearly heatmap / monthly / weekday 这些
/// **按天粒度、跨设备**的派生统计全部读这张表，避免每 5s 在 MainActor 上重扫整张桶表
/// （扫描量随历史线性增长，是热刷新卡顿的主因）。写路径在 `DataStore.ingest` 里跟桶表用
/// **同一批 delta** 同步 upsert，两表逐日恒等、天然锁步。
///
/// 隐私边界：粒度严格按天（`day` = startOfDay）、只到 `KeyCategory` 类别级、跨设备聚合——
/// 信息量是 `KeystrokeBucket` 的真子集（去掉了 5s 子日时序和 deviceKey），不新增任何泄露面。
@Model
final class DailySummary {
    #Index<DailySummary>([\.daySequence], [\.dayID])
    var dayID: UUID?
    var daySequence: Int64?

    var legacyDay: Date?
    var day: Date   // startOfDay (local)
    var total: Int
    var backspaces: Int
    var modifiers: Int
    var letters: Int
    var digits: Int
    var space: Int
    var other: Int
    /// 当天峰值 KPM,**与 Live KPM 同口径**(= `peakKPM(liveCaliberSeries(当天全设备桶))`,5s 桶
    /// → 不对称 EMA)。峰值是非线性、不能增量累加的量,所以由写路径**重算当天**、backfill 重算历史
    /// (过去日一旦不再写入即冻结);今天还会与实时 `todayLivePeak` 取 max。
    /// 默认 0 让 DailySummary 加这个字段走 SwiftData 轻量迁移。
    var peakKPM: Int = 0
    /// 当天 forward-delete 键(`⌦` / `fn+delete`,HID usage `0x4C`)的计数,= `KeyPressCount(0x4C)`
    /// 的按天上卷缓存。给 Delete Rate 的 `allDeletes` 口径用(`delete = backspaces + forwardDeletes`),
    /// 让今日/7日基线/全历史 Records 走索引化的按天表,而不是按 usage 扫无索引的 KeyPressCount。
    /// 可加量,写路径与 backfill 都直接累加 / 求和。默认 0 走 SwiftData 轻量迁移。
    var forwardDeletes: Int = 0

    init(day: Date, total: Int = 0, backspaces: Int = 0, modifiers: Int = 0,
         letters: Int = 0, digits: Int = 0, space: Int = 0, other: Int = 0,
         peakKPM: Int = 0, forwardDeletes: Int = 0) {
        self.day = day
        self.total = total
        self.backspaces = backspaces
        self.modifiers = modifiers
        self.letters = letters
        self.digits = digits
        self.space = space
        self.other = other
        self.peakKPM = peakKPM
        self.forwardDeletes = forwardDeletes
    }
}

/// `KeystrokeBucket` 的「按天 × 每设备」上卷,只存总数。给 per-device 30 天趋势
/// (`dailyHistoryByDevice`,Sources / Dashboard 的每设备 sparkline)用,避免切日期时扫 30 天
/// 桶表。隐私边界同 [[DailySummary]]——按天、跨类别聚合,信息量是桶的真子集。
@Model
final class DeviceDailySummary {
    var dayID: UUID?
    var daySequence: Int64?

    #Index<DeviceDailySummary>([\.day, \.deviceKey], [\.daySequence], [\.dayID])
    var legacyDay: Date?
    var day: Date            // startOfDay (local)
    var deviceKey: String
    var total: Int
    /// 这把键盘当天达到的最高瞬时 KPM,**与 Live KPM 同口径**(每设备实时 EMA gauge 实测,
    /// 由 `AppState` 经 `DataStore.setDevicePeakKPM` 单调 max 回填)。纯聚合标量——只是「这把键盘
    /// 今天最快多少」,无内容、无序列、无子日时序,隐私级别同 `total`。app 没在跑那天为 0,
    /// Keyboards 页对那些天回退到桶重建。默认 0 让加字段走 SwiftData 轻量迁移。
    var peakKPM: Int = 0

    init(day: Date, deviceKey: String, total: Int = 0, peakKPM: Int = 0) {
        self.day = day
        self.deviceKey = deviceKey
        self.total = total
        self.peakKPM = peakKPM
    }
}

/// Per-app 的「按天 × bundleID」上卷:击键 + 左键点击 + 前台秒数 + 最新显示名。给 Apps tab 的
/// Week/Month/All 窗口聚合用,避免宽扫 5s 的 `AppKeystrokeBucket` / `AppForegroundBucket`。隐私
/// 边界同源桶:只有 bundle ID + 本地化名 + 计数,绝无窗口标题 / URL / 输入内容。
@Model
final class AppDailySummary {
    var dayID: UUID?
    var daySequence: Int64?

    #Index<AppDailySummary>([\.day, \.bundleID], [\.daySequence], [\.dayID])
    var legacyDay: Date?
    var day: Date            // startOfDay (local)
    var bundleID: String
    var displayName: String
    var keystrokes: Int
    var leftClicks: Int = 0
    var foregroundSeconds: Int = 0

    init(day: Date, bundleID: String, displayName: String,
         keystrokes: Int = 0, leftClicks: Int = 0, foregroundSeconds: Int = 0) {
        self.day = day
        self.bundleID = bundleID
        self.displayName = displayName
        self.keystrokes = keystrokes
        self.leftClicks = leftClicks
        self.foregroundSeconds = foregroundSeconds
    }
}

/// `MouseBucket` 的按天上卷(跨合成 deviceKey 聚合)。给 mouse view 的 30 天点击 / 滚动趋势
/// 和七日鼠标基线用,避免切日期 / 刷新鼠标时扫 30 天 `MouseBucket`。隐私边界:只有按钮计数
/// 和滚动行数,无坐标、无子日时序。
@Model
final class MouseDailySummary {
    #Index<MouseDailySummary>([\.daySequence], [\.dayID])
    var dayID: UUID?
    var daySequence: Int64?

    var legacyDay: Date?
    var day: Date   // startOfDay (local)
    var leftClicks: Int
    var rightClicks: Int
    var middleClicks: Int
    var scrollLines: Int

    init(day: Date, leftClicks: Int = 0, rightClicks: Int = 0, middleClicks: Int = 0, scrollLines: Int = 0) {
        self.day = day
        self.leftClicks = leftClicks
        self.rightClicks = rightClicks
        self.middleClicks = middleClicks
        self.scrollLines = scrollLines
    }
}

/// 「打字 vs 点按」模式的按天上卷(Balance 页):把当天 5s 桶逐槽分类(只键盘=typing、
/// 只鼠标(点击+滚动)=pointing、两者都有=mixed)后的三类活跃秒数。给 90 天+ 趋势用,避免
/// 开页扫宽窗口双桶表(与三张 daily 汇总表同一存在理由)。由维护任务(`RuntimeStoreWriter.maintainTime`,
/// 水位线驱动)对**已结束的日子**上卷;「今天」由快照路径从当天桶现算、不读本表。
/// 隐私边界:按天 × 三个秒数,是 5s 桶时序的真子集(粒度只减不增),无设备、无类别、无子日时序。
@Model
final class DailyModeSummary {
    #Index<DailyModeSummary>([\.daySequence], [\.dayID])
    var dayID: UUID?
    var daySequence: Int64?

    var legacyDay: Date?
    var day: Date   // startOfDay (local)
    var typingSeconds: Int
    var pointingSeconds: Int
    var mixedSeconds: Int

    init(day: Date, typingSeconds: Int = 0, pointingSeconds: Int = 0, mixedSeconds: Int = 0) {
        self.day = day
        self.typingSeconds = typingSeconds
        self.pointingSeconds = pointingSeconds
        self.mixedSeconds = mixedSeconds
    }
}

@Model
final class ModifierComboRecord {
    var dayID: UUID?
    var daySequence: Int64?

    #Index<ModifierComboRecord>([\.day, \.deviceKey], [\.daySequence], [\.dayID])
    var legacyDay: Date?
    var day: Date            // 当日 startOfDay
    var deviceKey: String
    var modifiers: String    // "⌘" / "⌘⇧" / "⌃⌥⌘"
    var baseKey: String      // "C" / "V" / "⌫"
    var count: Int

    init(day: Date, deviceKey: String, modifiers: String, baseKey: String, count: Int) {
        self.day = day
        self.deviceKey = deviceKey
        self.modifiers = modifiers
        self.baseKey = baseKey
        self.count = count
    }
}

/// Per-app 击键数 5 秒桶。隐私边界：只存 bundle ID + 本地化名称，绝不存窗口标题、URL、
/// 任何输入内容。粒度跟 KeystrokeBucket 对齐——总数即可，不再按 KeyCategory 拆分
/// （per-app 已经够敏感了，按类别细化是额外的信息泄露）。
@Model
final class AppKeystrokeBucket {
    var dayID: UUID?
    var daySequence: Int64?
    var contextID: UUID?
    var resolutionSeconds: Double?
    var bucketEnd: Date?
    var assignmentQuality: String?

    #Index<AppKeystrokeBucket>([\.bundleID, \.timestamp], [\.timestamp], [\.daySequence], [\.dayID], [\.daySequence, \.timestamp], [\.assignmentQuality])
    var bundleID: String
    var displayName: String
    var timestamp: Date          // 5 秒桶起点
    var keystrokes: Int
    var leftClicks: Int

    init(bundleID: String, displayName: String, timestamp: Date,
         keystrokes: Int = 0, leftClicks: Int = 0) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.timestamp = timestamp
        self.keystrokes = keystrokes
        self.leftClicks = leftClicks
    }
}

/// Per-app 前台 active 秒数 5 秒桶。
@Model
final class AppForegroundBucket {
    var dayID: UUID?
    var daySequence: Int64?
    var contextID: UUID?
    var resolutionSeconds: Double?
    var bucketEnd: Date?
    var assignmentQuality: String?

    #Index<AppForegroundBucket>([\.bundleID, \.timestamp], [\.timestamp], [\.daySequence], [\.dayID], [\.daySequence, \.timestamp], [\.assignmentQuality])
    var bundleID: String
    var displayName: String
    var timestamp: Date          // 5 秒桶起点
    var seconds: Int

    init(bundleID: String, displayName: String, timestamp: Date, seconds: Int = 0) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.timestamp = timestamp
        self.seconds = seconds
    }
}

/// 鼠标事件的 5 秒桶。粒度跟 KeystrokeBucket 对齐——按 (deviceKey, bucketStart) upsert。
/// 隐私边界：只存按钮按下的次数和滚动行数，不存任何坐标、不存设备相对位移。
@Model
final class MouseBucket {
    var dayID: UUID?
    var daySequence: Int64?
    var contextID: UUID?
    var resolutionSeconds: Double?
    var bucketEnd: Date?
    var assignmentQuality: String?

    #Index<MouseBucket>([\.deviceKey, \.timestamp], [\.timestamp], [\.daySequence], [\.dayID], [\.daySequence, \.timestamp], [\.assignmentQuality])
    var deviceKey: String
    var timestamp: Date      // 5 秒桶起点
    var leftClicks: Int
    var rightClicks: Int
    var middleClicks: Int
    var scrollLines: Int

    init(deviceKey: String, timestamp: Date,
         leftClicks: Int = 0, rightClicks: Int = 0,
         middleClicks: Int = 0, scrollLines: Int = 0) {
        self.deviceKey = deviceKey
        self.timestamp = timestamp
        self.leftClicks = leftClicks
        self.rightClicks = rightClicks
        self.middleClicks = middleClicks
        self.scrollLines = scrollLines
    }
}

/// 一次开机事件。粒度：每次启动一行（按 `startedAt` 唯一）。隐私边界：只有
/// 「开机时刻」一个字段，没有用户活动信息——纯粹用来画 reboot calendar。
@Model
final class BootEvent {
    @Attribute(.unique) var startedAt: Date

    init(startedAt: Date) {
        self.startedAt = startedAt
    }
}

/// 每天的活跃秒 / 空闲秒。粒度严格按天，无子日时序——「活跃」由 IdleWatcher 定义
/// (距上次任意输入 < 60 秒)。
@Model
final class ActivityBucket {
    #Index<ActivityBucket>([\.daySequence], [\.dayID])
    var dayID: UUID?
    var daySequence: Int64?

    var legacyDay: Date?
    var day: Date   // startOfDay (local)
    var activeSeconds: Int
    var idleSeconds: Int

    init(day: Date, activeSeconds: Int = 0, idleSeconds: Int = 0) {
        self.day = day
        self.activeSeconds = activeSeconds
        self.idleSeconds = idleSeconds
    }
}

/// 鼠标点击热力图的固定网格尺寸。粗网格 = 隐私友好（定位不到精确控件）+ 渲染清爽。
/// 64×40 ≈ 16:10，贴近常见 Mac 显示比例。改这个值会让历史格子坐标错位，别轻易动。
enum MouseHeatmapGrid {
    static let cols = 64
    static let rows = 40
}

/// 鼠标点击热力图的按天聚合格子。隐私边界：屏幕坐标在采集回调（CGEventTap）里
/// **立即量化**成「落在哪块屏 + 该屏内 `MouseHeatmapGrid` 网格的格子索引」，原始像素
/// 坐标永远不进入数据通路、不落库。粒度严格按天、无子日时序——只能画出「点击大致
/// 集中在哪块屏的哪些区域」，无法重建点了哪个具体控件或任何输入内容。
///
/// `displayKey` 是显示器的硬件标识（vendor-model-serial，见 `DisplayInfo.key`）——
/// 跟我们已经存的键盘 vendor/product/serial 一个性质，是设备元数据、不是输入内容。
/// 默认值 `""` 让加这个字段走 SwiftData 轻量迁移；老数据（迁移前的 union 网格行）
/// 会留着 `""`，查询层按 `displayKey != ""` 滤掉。
@Model
final class MouseClickCell {
    var dayID: UUID?
    var daySequence: Int64?

    #Index<MouseClickCell>([\.day], [\.daySequence], [\.dayID])
    var legacyDay: Date?
    var day: Date            // startOfDay (local)
    var displayKey: String = ""   // DisplayInfo.key —— 落在哪块屏
    var gridX: Int           // 0..<MouseHeatmapGrid.cols（该屏内）
    var gridY: Int           // 0..<MouseHeatmapGrid.rows（该屏内）
    var button: Int          // 0 = left, 1 = right, 2 = middle
    var count: Int

    init(day: Date, displayKey: String, gridX: Int, gridY: Int, button: Int, count: Int) {
        self.day = day
        self.displayKey = displayKey
        self.gridX = gridX
        self.gridY = gridY
        self.button = button
        self.count = count
    }
}

/// Per-key daily count. 隐私边界：粒度严格限制为「每天 × 每设备 × 每键码」，
/// 不存任何时间戳子日粒度，因此无法重建按键序列或恢复文本。
@Model
final class KeyPressCount {
    var dayID: UUID?
    var daySequence: Int64?

    #Index<KeyPressCount>([\.deviceKey, \.day], [\.day], [\.daySequence], [\.dayID])
    var deviceKey: String
    var legacyDay: Date?
    var day: Date            // startOfDay (local)
    var usagePage: Int       // HID usage page (0x07 = Keyboard, 0x0C = Consumer)
    var usage: Int           // HID usage code within page
    var count: Int

    init(deviceKey: String, day: Date, usagePage: Int, usage: Int, count: Int) {
        self.deviceKey = deviceKey
        self.day = day
        self.usagePage = usagePage
        self.usage = usage
        self.count = count
    }
}
