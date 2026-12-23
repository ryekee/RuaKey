// per-app / per-device 查询(从 StatsQueries.swift 机械拆出,行为零变化)
import Foundation
import SQLite3
import SwiftData

extension StatsQueries {
    // MARK: - Per-app

    /// 单日 per-app 汇总（按 keystrokes desc 排）。把 AppKeystrokeBucket 和
    /// AppForegroundBucket 按 bundleID join 起来，组装成 AppShare 列表。
    static func appShares(context: ModelContext, day: Date, limit: Int = 25) -> [AppShare] {
        let start = TimeQueryContext.label(day, context: context)
        let end = TimeQueryContext.calendar(context).date(byAdding: .day, value: 1, to: start) ?? start
        if TimeQueryContext.hasLedger(context) {
            return appSharesRange(context: context, from: start, to: end, limit: limit)
        }
        let keyRows = TimeQueryContext.rows(AppKeystrokeBucket.self, context: context, from: start, to: end)
        let foreRows = TimeQueryContext.rows(AppForegroundBucket.self, context: context, from: start, to: end)

        var byBundle: [String: AppShare] = [:]
        for r in keyRows {
            var share = byBundle[r.bundleID] ?? AppShare(
                id: r.bundleID,
                displayName: r.displayName,
                keystrokes: 0,
                leftClicks: 0,
                foregroundSeconds: 0
            )
            share.keystrokes += r.keystrokes
            share.leftClicks += r.leftClicks
            if !r.displayName.isEmpty { share.displayName = r.displayName }
            byBundle[r.bundleID] = share
        }
        for r in foreRows {
            var share = byBundle[r.bundleID] ?? AppShare(
                id: r.bundleID,
                displayName: r.displayName,
                keystrokes: 0,
                leftClicks: 0,
                foregroundSeconds: 0
            )
            share.foregroundSeconds += r.seconds
            if !r.displayName.isEmpty { share.displayName = r.displayName }
            byBundle[r.bundleID] = share
        }
        return byBundle.values
            .sorted { lhs, rhs in
                // keystrokes desc, foreground time desc, name asc
                if lhs.keystrokes != rhs.keystrokes { return lhs.keystrokes > rhs.keystrokes }
                if lhs.foregroundSeconds != rhs.foregroundSeconds {
                    return lhs.foregroundSeconds > rhs.foregroundSeconds
                }
                return lhs.displayName < rhs.displayName
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 窗口内 per-app 汇总,读 `AppDailySummary`(按天上卷,Week/Month/All 不宽扫 5s 桶)。[from,to) 按天对齐。
    static func appSharesRange(context: ModelContext, from: Date, to: Date, limit: Int = .max) -> [AppShare] {
        let predicate = #Predicate<AppDailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<AppDailySummary>(predicate: predicate))) ?? []
        var byBundle: [String: AppShare] = [:]
        for r in rows {
            var share = byBundle[r.bundleID]
                ?? AppShare(id: r.bundleID, displayName: r.displayName, keystrokes: 0, leftClicks: 0, foregroundSeconds: 0)
            share.keystrokes += r.keystrokes
            share.leftClicks += r.leftClicks
            share.foregroundSeconds += r.foregroundSeconds
            if !r.displayName.isEmpty { share.displayName = r.displayName }
            byBundle[r.bundleID] = share
        }
        return byBundle.values
            .sorted { lhs, rhs in
                if lhs.keystrokes != rhs.keystrokes { return lhs.keystrokes > rhs.keystrokes }
                if lhs.foregroundSeconds != rhs.foregroundSeconds { return lhs.foregroundSeconds > rhs.foregroundSeconds }
                return lhs.displayName < rhs.displayName
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 窗口内每设备击键 breakdown(读 `DeviceDailySummary`)。给 Keyboards tab 的窗口聚合。
    static func deviceBreakdownRange(
        context: ModelContext, from: Date, to: Date, keyboards: [KeyboardRecord],
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [KeyboardBreakdown] {
        let resolver = keyboardIdentityResolver(
            identitySnapshot: identitySnapshot, keyboards: keyboards
        )
        let predicate = #Predicate<DeviceDailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<DeviceDailySummary>(predicate: predicate))) ?? []
        var sums: [String: Int] = [:]
        for r in rows {
            sums[resolver.canonicalID(for: r.deviceKey), default: 0] += r.total
        }
        let grand = sums.values.reduce(0, +)
        return sums.map { (key, count) -> KeyboardBreakdown in
            let transport = resolver.transport(forCanonicalID: key)
            return KeyboardBreakdown(id: key, displayName: resolver.displayName(for: key),
                                     transport: transport.isEmpty ? "unknown" : transport,
                                     keystrokes: count, share: grand > 0 ? Double(count) / Double(grand) : 0)
        }.sorted { $0.keystrokes > $1.keystrokes }
    }

    /// 窗口内每设备打字画像(读 `KeystrokeBucket`)。给 Keyboards tab 的均速/峰值/删除占比。
    /// **PEAK** = `max(桶重建, 存的精确峰值)`,与 Dashboard 的 Peak KPM / Live KPM 同口径:
    /// app 在跑那天 `DeviceDailySummary.peakKPM` 是每设备 live gauge 实测的精确值(捕得到 5s 内
    /// 成簇,通常 ≥ 重建);没在跑那天该值=0,回退到 `liveCaliberSeries` 桶重建。取窗口内各天 max。
    /// **AVG** = 活跃 5s 桶上的持续均速 `总击键 /(活跃桶数 × 5s)× 60`,口径中性、恒 ≤ peak。
    /// **DELETE RATE** 随 `mode`:`backspaceOnly` 只用桶里的 `backspaces`;`allDeletes` 额外按设备从
    /// `KeyPressCount`(`⌦`, 0x4C,窗口内、`[deviceKey,day]` 索引)求和——这是唯一从 KeyPressCount 派生处。
    static func deviceTypingProfilesRange(
        context: ModelContext, from: Date, to: Date, deleteMode: DeleteRateMode,
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [String: DeviceTypingProfile] {
        let resolver = KeyboardIdentityResolver(snapshot: identitySnapshot)
        let byDevice = profileBuckets(context: context, from: from, to: to, resolver: resolver)
        // 每设备「当天精确峰值」(live gauge 实测,落 DeviceDailySummary.peakKPM)——取窗口内各天 max。
        let fromDay = TimeQueryContext.calendar(context).startOfDay(for: from)
        let dsPred = #Predicate<DeviceDailySummary> { $0.day >= fromDay && $0.day < to }
        var storedPeak: [String: Int] = [:]
        for r in (try? context.fetch(FetchDescriptor<DeviceDailySummary>(predicate: dsPred))) ?? [] {
            let canonicalID = resolver.canonicalID(for: r.deviceKey)
            storedPeak[canonicalID] = max(storedPeak[canonicalID] ?? 0, r.peakKPM)
        }
        // allDeletes 口径:每设备 forward-delete(⌦)= 窗口内 KeyPressCount(0x4C) 按设备求和。
        var forwardDel: [String: Int] = [:]
        if deleteMode == .allDeletes {
            let fwdPred = #Predicate<KeyPressCount> {
                $0.day >= fromDay && $0.day < to && $0.usagePage == 0x07 && $0.usage == 0x4C
            }
            for r in (try? context.fetch(FetchDescriptor<KeyPressCount>(predicate: fwdPred))) ?? [] {
                forwardDel[resolver.canonicalID(for: r.deviceKey), default: 0] += r.count
            }
        }
        let step = EventAggregator.bucketSeconds
        var out: [String: DeviceTypingProfile] = [:]
        for (key, buckets) in byDevice {
            let total = buckets.total
            let backs = buckets.backspaces
            let activeBuckets = buckets.activeSlots
            let avg = activeBuckets > 0
                ? Int((Double(total) / (Double(activeBuckets) * step) * 60.0).rounded()) : 0
            // 再 max 上 avg:storedPeak=0 的历史日(升级前/backfill)EMA 重建首步只到 raw 的 ~0.97,
            // 单桶 burst 时会出现 AVG > PEAK 的矛盾读数——peak 语义上恒 ≥ avg,补齐。
            let knownPeak = max(storedPeak[key] ?? 0, avg)
            // EMA is a weighted average of the previous rate and the current raw rate.
            // Co-timed member buckets are combined before applying this upper bound.
            let upperBound = Double(buckets.maxKeysAtTime) * (60.0 / step)
            let peak = Double(knownPeak) >= upperBound ? knownPeak :
                max(knownPeak, liveCaliberSeries(totalsByTime: buckets.totalsByTime).lazy.map(\.kpm).max() ?? 0)
            let deletes = backs + (deleteMode == .allDeletes ? (forwardDel[key] ?? 0) : 0)
            out[key] = DeviceTypingProfile(
                id: key, avgKPM: avg, peakKPM: peak,
                deleteRate: total > 0 ? Double(deletes) / Double(total) : 0,
                total: total
            )
        }
        return out
    }

    private struct ProfileBuckets {
        var total = 0
        var backspaces = 0
        var activeSlots = 0
        var totalsByTime: [Date: Int] = [:]
        var maxKeysAtTime = 0

        mutating func add(time: Date, keys: Int, backs: Int, slots: Int, resolution: Double?) {
            total += keys
            backspaces += backs
            guard keys > 0 else { return }
            activeSlots += slots
            if resolution.map({ $0 <= 5 }) ?? (slots == 1) {
                let combined = (totalsByTime[time] ?? 0) + keys
                totalsByTime[time] = combined
                maxKeysAtTime = max(maxKeysAtTime, combined)
            }
        }
    }

    private static func profileBuckets(context: ModelContext, from: Date, to: Date,
                                       resolver: KeyboardIdentityResolver) -> [String: ProfileBuckets] {
        if from == .distantPast, to == .distantFuture, TimeQueryContext.hasLedger(context),
           let saved = withReadOnlyStore(context: context, { savedProfileBuckets(db: $0, resolver: resolver) }) {
            return saved
        }
        var result: [String: ProfileBuckets] = [:]
        for row in TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: from, to: to) {
            let key = resolver.canonicalID(for: row.deviceKey)
            result[key, default: ProfileBuckets()].add(time: row.timestamp, keys: row.total,
                backs: row.backspaces, slots: row.activeSlots, resolution: row.resolutionSeconds)
        }
        return result
    }

    private static func savedProfileBuckets(db: OpaquePointer, resolver: KeyboardIdentityResolver) -> [String: ProfileBuckets]? {
        let sql = """
        \(lifetimeKeyboardBucketsSQL)
        SELECT ZDEVICEKEY, ZTIMESTAMP, ZTOTAL, ZBACKSPACES, ZACTIVESLOTS, ZRESOLUTIONSECONDS
        FROM selected
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_double(statement, 1, Date.distantPast.timeIntervalSinceReferenceDate) == SQLITE_OK,
              sqlite3_bind_double(statement, 2, Date.distantFuture.timeIntervalSinceReferenceDate) == SQLITE_OK
        else { return nil }
        var result: [String: ProfileBuckets] = [:]
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let device = sqlite3_column_text(statement, 0) else { return nil }
                let key = resolver.canonicalID(for: String(cString: device))
                let time = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 1))
                let resolution = sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 5)
                result[key, default: ProfileBuckets()].add(time: time, keys: Int(sqlite3_column_int64(statement, 2)),
                    backs: Int(sqlite3_column_int64(statement, 3)), slots: Int(sqlite3_column_int64(statement, 4)),
                    resolution: resolution)
            case SQLITE_DONE:
                return result
            default:
                return nil
            }
        }
    }

}
