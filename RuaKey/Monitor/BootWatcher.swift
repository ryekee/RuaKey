import Foundation
import SwiftData
import os.log

/// 记录这台机器的开机时刻。每次 App 启动调一次 `recordCurrentBootIfNeeded`：
/// boot 时刻从 `sysctl(KERN_BOOTTIME)` 读（内核记录的真实开机墙钟时刻），取整到秒
/// （防止浮点抖动产生重复行）并 upsert 到 BootEvent。
///
/// ⚠️ 不要用 `Date() - systemUptime` 估算——`systemUptime` 是**唤醒时长**(睡眠不走表),
/// 估出来的 boot 时刻会随累计睡眠时间向后漂移,同一次开机在多次启动间(中间睡过觉)
/// 算出不同值 → 按秒相等去重失效,产生重复 BootEvent 行。
///
/// 隐私边界：只有一个 timestamp 字段，没有任何用户活动信息。
@MainActor
final class BootWatcher {
    private static func currentBootDate() -> Date {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        if sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 {
            return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))   // 秒粒度,天然去抖
        }
        // sysctl 失败兜底:旧估算法(含睡眠漂移,聊胜于无)。
        let raw = Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
        return Date(timeIntervalSinceReferenceDate: raw.timeIntervalSinceReferenceDate.rounded())
    }

    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "BootWatcher")

    @discardableResult
    func recordCurrentBootIfNeeded() -> Date {
        let bootDate = Self.currentBootDate()
        let context = ModelContext(DataStore.shared.container)
        // 容差去重:KERN_BOOTTIME 在墙钟被步进(NTP 校时/睡醒重同步)时会被内核重算,同一次
        // 开机在多次启动间可能差几秒 —— 精确相等会插重复行,±120s 内视为同一次开机。
        let lo = bootDate.addingTimeInterval(-120)
        let hi = bootDate.addingTimeInterval(120)
        let predicate = #Predicate<BootEvent> { $0.startedAt >= lo && $0.startedAt <= hi }
        let descriptor = FetchDescriptor<BootEvent>(predicate: predicate)
        if let existing = (try? context.fetch(descriptor))?.first {
            return existing.startedAt
        }
        let rec = BootEvent(startedAt: bootDate)
        context.insert(rec)
        do {
            try context.save()
        } catch {
            log.error("BootEvent save failed: \(error.localizedDescription, privacy: .public)")
        }
        return bootDate
    }
}
