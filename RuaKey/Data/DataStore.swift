import Foundation
import SwiftData
import SQLite3
import os.log

/// SwiftData container + 启动/管理写入包装。Monitor 运行期写入走
/// `RuntimeStoreWriter` 的后台 ModelContext；这里的 MainActor context 仅保留给擦除。
@MainActor
final class DataStore {
    static let shared = DataStore()

    let container: ModelContainer
    private let writeContext: ModelContext
    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "DataStore")

    private init() {
        let schema = Schema(versionedSchema: RuaKeySchemaV3.self)
        if AppState.isRunningTests || AppState.isBriefPreview {
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do { container = try ModelContainer(for: schema, configurations: [config]) }
            catch { fatalError("Failed to create isolated preview/test container: \(error)") }
            writeContext = ModelContext(container)
            writeContext.autosaveEnabled = false
            return
        }
        let url = Self.storeURL()
        // 恢复旧版本已排队的一次性磁盘回收:上次会话的维护 prune 释放了大量页,但 store 建库时
        // auto_vacuum=INCREMENTAL,删行只把页挂进 freelist、不自动缩文件。趁此刻 SwiftData 还没打开库
        // (进程刚起、独占访问)用裸 SQLite3 VACUUM 一次,把历史膨胀(持久历史 + 旧前台桶)占的空间
        // 还给系统。只做一次:做完置 didReclaim,之后维护释放的页由后续写入复用、文件基本走平,不再 VACUUM。
        if UserDefaults.standard.bool(forKey: Self.pendingVacuumKey) {
            switch Self.vacuumStore(at: url) {
            case .reclaimed, .skipped:
                // 回收成功,或本就没什么可回收 → 一次性回收落定,以后不再为此 VACUUM。
                UserDefaults.standard.set(false, forKey: Self.pendingVacuumKey)
                UserDefaults.standard.set(true, forKey: Self.didReclaimKey)
            case .failed:
                // checkpoint/VACUUM 失败(磁盘满/被占)→ 保留 pending、不置 didReclaim,下次启动重试,留痕。
                log.error("vacuumStore failed; will retry reclaim next launch")
            }
        }
        let config = ModelConfiguration(schema: schema, url: url)
        do {
            container = try ModelContainer(
                for: schema,
                migrationPlan: RuaKeyMigrationPlan.self,
                configurations: [config]
            )
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
        writeContext = ModelContext(container)
        writeContext.autosaveEnabled = false
        // Timezone migration preserves existing daily truth. Historical repair flags
        // from pre-0.2 releases are not a safe upgrade trigger and never run here.

    }

    /// 把某一天已算好的峰值 KPM 写回 `DailySummary`（peak 非线性、写路径不便重算，由 AppState
    /// 在刷新时用它已经算出的 peak 回填）。**单调只升不降**：已存值可能含当日 live 滑窗分量
    /// （口径高于事后从 5s 桶重建的 20s 窗值），重启/回看历史日触发的回填若直接覆盖会把
    /// 历史峰值静默改小。仅当该天已有 summary 行才更新（无数据的空日不需要）。
    /// Context 版不在内部 save，供后台 writer 与同批其他增量共享一次事务。
    nonisolated static func setDailyPeakKPM(day: Date, peakKPM: Int, context: ModelContext) {
        let start = Calendar.current.startOfDay(for: day)
        let predicate = #Predicate<DailySummary> { $0.day == start }
        var descriptor = FetchDescriptor<DailySummary>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let s = (try? context.fetch(descriptor))?.first,
              peakKPM > s.peakKPM else { return }
        s.peakKPM = peakKPM
    }

    /// 每设备当天峰值 KPM 的单调 max 回填(`DeviceDailySummary.peakKPM`)——由每设备 live gauge
    /// 由 EventAggregator 的统一 FlushBatch 经 RuntimeStoreWriter 调，口径同 Live KPM。
    /// 写「今天」那行;行不存在则建(total=0,等
    /// 5s 桶 flush 由 `ingestDailyAggregates` 累加 total)。只升不降,与 `setDailyPeakKPM` 同语义。
    /// `day` 由 flush 产生时显式传入，避免后台排队跨午夜后写错自然日。
    nonisolated static func setDevicePeakKPM(
        day: Date,
        deviceKey: String,
        peakKPM: Int,
        context: ModelContext
    ) {
        let predicate = #Predicate<DeviceDailySummary> { $0.day == day && $0.deviceKey == deviceKey }
        var descriptor = FetchDescriptor<DeviceDailySummary>(predicate: predicate)
        descriptor.fetchLimit = 1
        if let s = (try? context.fetch(descriptor))?.first {
            guard peakKPM > s.peakKPM else { return }
            s.peakKPM = peakKPM
        } else {
            context.insert(DeviceDailySummary(day: day, deviceKey: deviceKey, total: 0, peakKPM: peakKPM))
        }
    }

    // MARK: - File location

    private static func storeURL() -> URL {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("RuaKey", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("RuaKey.store")
    }

    // MARK: - Writes

    /// 设备首次见到时记录；之后只更新 lastSeenAt
    /// Context 版不在内部 save，供运行时 writer 合批。
    nonisolated static func upsertKeyboard(_ info: HIDDeviceInfo, context: ModelContext) {
        let key = info.id
        let predicate = #Predicate<KeyboardRecord> { $0.deviceKey == key }
        let descriptor = FetchDescriptor<KeyboardRecord>(predicate: predicate)
        if let existing = (try? context.fetch(descriptor))?.first {
            existing.lastSeenAt = .now
            existing.displayName = info.displayName
            existing.transport = info.transport
        } else {
            let rec = KeyboardRecord(
                deviceKey: info.id,
                displayName: info.displayName,
                transport: info.transport,
                vendorID: info.vendorID,
                productID: info.productID,
                serialNumber: info.serialNumber,
                locationID: info.locationID
            )
            context.insert(rec)
        }
    }

    /// 键盘 5s 批次的 context 版。只做 upsert，不自行 save。
    nonisolated static func ingestKeyboard(
        buckets: [EventAggregator.BucketSnapshot],
        combos: [EventAggregator.ComboSnapshot],
        keyDeltas: [EventAggregator.KeyDelta] = [],
        context: ModelContext
    ) {
        for snap in buckets {
            let dk = snap.deviceKey
            let ts = snap.bucketStart
            let predicate = #Predicate<KeystrokeBucket> {
                $0.deviceKey == dk && $0.timestamp == ts
            }
            let descriptor = FetchDescriptor<KeystrokeBucket>(predicate: predicate)
            if let existing = (try? context.fetch(descriptor))?.first {
                existing.total += snap.total
                existing.backspaces += snap.backspaces
                existing.modifiers += snap.modifiers
                existing.letters += snap.letters
                existing.digits += snap.digits
                existing.space += snap.space
                existing.other += snap.other
            } else {
                let rec = KeystrokeBucket(
                    deviceKey: snap.deviceKey,
                    timestamp: snap.bucketStart,
                    total: snap.total,
                    backspaces: snap.backspaces,
                    modifiers: snap.modifiers,
                    letters: snap.letters,
                    digits: snap.digits,
                    space: snap.space,
                    other: snap.other
                )
                context.insert(rec)
            }
        }
        for snap in combos {
            let day = snap.day
            let dk = snap.deviceKey
            let mods = snap.modifiers
            let base = snap.baseKey
            let predicate = #Predicate<ModifierComboRecord> {
                $0.day == day && $0.deviceKey == dk && $0.modifiers == mods && $0.baseKey == base
            }
            let descriptor = FetchDescriptor<ModifierComboRecord>(predicate: predicate)
            if let existing = (try? context.fetch(descriptor))?.first {
                existing.count += snap.count
            } else {
                let rec = ModifierComboRecord(
                    day: snap.day,
                    deviceKey: snap.deviceKey,
                    modifiers: snap.modifiers,
                    baseKey: snap.baseKey,
                    count: snap.count
                )
                context.insert(rec)
            }
        }
        ingestKeyDeltas(keyDeltas, context: context)
        // forward-delete(⌦, usage 0x4C)按天上卷进 DailySummary.forwardDeletes —— 和 KeyPressCount
        // 同一批 delta,逐日恒等。delta.day 已是 startOfDay,与 ingestDailyAggregates 的 byDay 同键。
        var forwardByDay: [Date: Int] = [:]
        for d in keyDeltas where d.usagePage == 0x07 && d.usage == 0x4C {   // 0x07 = Keyboard page, 0x4C = ⌦
            forwardByDay[d.day, default: 0] += d.delta
        }
        ingestDailyAggregates(from: buckets, forwardByDay: forwardByDay, context: context)
    }

    /// 把这批 5s 桶快照按天上卷，同步累加到 `DailySummary`(跨设备)和 `DeviceDailySummary`
    /// (每设备)。与上面的 `KeystrokeBucket` upsert 用**同一批 delta**，逐日恒等。一批通常同属
    /// 一天，跨午夜时才有 2 天，故 per-flush fetch = O(distinctDays·distinctDevice)(实际极小)。
    /// peakKPM 不在此维护——它非线性，由 `AppState` 刷新时调 `setDailyPeakKPM` 用已算值回填。
    nonisolated private static func ingestDailyAggregates(
        from buckets: [EventAggregator.BucketSnapshot],
        forwardByDay: [Date: Int] = [:],
        context: ModelContext
    ) {
        guard !buckets.isEmpty else { return }
        let cal = Calendar.current
        var byDay: [Date: (total: Int, bksp: Int, mods: Int, letters: Int, digits: Int, space: Int, other: Int)] = [:]
        var byDevice: [String: (day: Date, device: String, total: Int)] = [:]
        for snap in buckets {
            let day = cal.startOfDay(for: snap.bucketStart)
            var e = byDay[day] ?? (0, 0, 0, 0, 0, 0, 0)
            e.total += snap.total; e.bksp += snap.backspaces; e.mods += snap.modifiers
            e.letters += snap.letters; e.digits += snap.digits; e.space += snap.space; e.other += snap.other
            byDay[day] = e
            let dk = "\(day.timeIntervalSinceReferenceDate)|\(snap.deviceKey)"
            var d = byDevice[dk] ?? (day, snap.deviceKey, 0)
            d.total += snap.total
            byDevice[dk] = d
        }
        for (day, e) in byDay {
            let fwd = forwardByDay[day] ?? 0
            let predicate = #Predicate<DailySummary> { $0.day == day }
            if let existing = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate)))?.first {
                existing.total += e.total; existing.backspaces += e.bksp; existing.modifiers += e.mods
                existing.letters += e.letters; existing.digits += e.digits; existing.space += e.space; existing.other += e.other
                existing.forwardDeletes += fwd
            } else {
                context.insert(DailySummary(
                    day: day, total: e.total, backspaces: e.bksp, modifiers: e.mods,
                    letters: e.letters, digits: e.digits, space: e.space, other: e.other,
                    forwardDeletes: fwd
                ))
            }
        }
        // forwardByDay 按**按键瞬间**的 startOfDay 分组,跨午夜的批次里,午夜后的 ⌦ 可能落在
        // 时间戳仍属前一天的桶里——其 day 在 byDay 中没有对应键,上面循环够不到。单独 upsert,
        // 保证 forwardDeletes 与 KeyPressCount(0x4C) 逐日恒等。
        for (day, fwd) in forwardByDay where fwd > 0 && byDay[day] == nil {
            let predicate = #Predicate<DailySummary> { $0.day == day }
            if let existing = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate)))?.first {
                existing.forwardDeletes += fwd
            } else {
                context.insert(DailySummary(day: day, forwardDeletes: fwd))
            }
        }
        for (_, d) in byDevice {
            let day = d.day, device = d.device
            let predicate = #Predicate<DeviceDailySummary> { $0.day == day && $0.deviceKey == device }
            if let existing = (try? context.fetch(FetchDescriptor<DeviceDailySummary>(predicate: predicate)))?.first {
                existing.total += d.total
            } else {
                context.insert(DeviceDailySummary(day: day, deviceKey: device, total: d.total))
            }
        }
    }

    /// Upserts per-key daily counts. Batches one fetch per (device, day) pair to keep
    /// per-flush IO at O(distinctDayDevicePairs) rather than O(distinctKeys).
    nonisolated private static func ingestKeyDeltas(_ deltas: [EventAggregator.KeyDelta], context: ModelContext) {
        guard !deltas.isEmpty else { return }
        struct DayDeviceKey: Hashable { let deviceKey: String; let day: Date }
        let grouped = Dictionary(grouping: deltas) {
            DayDeviceKey(deviceKey: $0.deviceKey, day: $0.day)
        }
        for (gk, groupDeltas) in grouped {
            let dk = gk.deviceKey
            let dayStart = gk.day
            let predicate = #Predicate<KeyPressCount> {
                $0.deviceKey == dk && $0.day == dayStart
            }
            let descriptor = FetchDescriptor<KeyPressCount>(predicate: predicate)
            let existing = (try? context.fetch(descriptor)) ?? []
            var byUsage: [Int64: KeyPressCount] = [:]
            for row in existing {
                byUsage[Self.composeUsageKey(page: UInt32(truncatingIfNeeded: row.usagePage), usage: UInt32(truncatingIfNeeded: row.usage))] = row
            }
            for delta in groupDeltas {
                let key = Self.composeUsageKey(page: delta.usagePage, usage: delta.usage)
                if let row = byUsage[key] {
                    row.count += delta.delta
                } else {
                    let rec = KeyPressCount(
                        deviceKey: delta.deviceKey,
                        day: delta.day,
                        usagePage: Int(delta.usagePage),
                        usage: Int(delta.usage),
                        count: delta.delta
                    )
                    context.insert(rec)
                    byUsage[key] = rec
                }
            }
        }
    }

    /// 把 (usagePage, usage) 打包成唯一字典键。**用全宽 UInt32 → UInt64 拼**,绝不窄化成
    /// 有符号 Int32 —— HID 的 usage 可能高位置位(≥ 0x8000_0000,某些厂商/Apple 私有元素),
    /// `Int32(usage)` 会 trap「Not enough bits」(0.4.6 主线程闪退根因),且符号扩展还会污染键。
    nonisolated private static func composeUsageKey(page: UInt32, usage: UInt32) -> Int64 {
        Int64(bitPattern: (UInt64(page) << 32) | UInt64(usage))
    }

    /// Per-app 击键 5 秒桶 upsert。
    /// Context 版不在内部 save，供统一 5s flush batch 合批。
    nonisolated static func ingestAppKeystrokes(
        _ snapshots: [EventAggregator.AppKeystrokeSnapshot],
        context: ModelContext
    ) {
        guard !snapshots.isEmpty else { return }
        for snap in snapshots {
            let bid = snap.bundleID
            let ts = snap.bucketStart
            let predicate = #Predicate<AppKeystrokeBucket> {
                $0.bundleID == bid && $0.timestamp == ts
            }
            let descriptor = FetchDescriptor<AppKeystrokeBucket>(predicate: predicate)
            if let existing = (try? context.fetch(descriptor))?.first {
                existing.keystrokes += snap.keystrokes
                existing.leftClicks += snap.leftClicks
                // 更新显示名（同 bundle 偶尔改名）
                if !snap.displayName.isEmpty {
                    existing.displayName = snap.displayName
                }
            } else {
                let rec = AppKeystrokeBucket(
                    bundleID: snap.bundleID,
                    displayName: snap.displayName,
                    timestamp: snap.bucketStart,
                    keystrokes: snap.keystrokes,
                    leftClicks: snap.leftClicks
                )
                context.insert(rec)
            }
        }
        ingestAppDaily(from: snapshots, context: context)
    }

    /// Per-app 击键 + 左键点击按天上卷到 `AppDailySummary`。与 `AppKeystrokeBucket` 同批 delta,
    /// 逐日恒等。foregroundSeconds 走 `ingestAppForeground` 那条。
    nonisolated private static func ingestAppDaily(
        from snapshots: [EventAggregator.AppKeystrokeSnapshot],
        context: ModelContext
    ) {
        let cal = Calendar.current
        struct Key: Hashable { let day: Date; let bid: String }
        var byKey: [Key: (name: String, ks: Int, lc: Int)] = [:]
        for snap in snapshots where snap.keystrokes > 0 || snap.leftClicks > 0 {
            let day = cal.startOfDay(for: snap.bucketStart)
            var e = byKey[Key(day: day, bid: snap.bundleID)] ?? (snap.displayName, 0, 0)
            if !snap.displayName.isEmpty { e.name = snap.displayName }
            e.ks += snap.keystrokes; e.lc += snap.leftClicks
            byKey[Key(day: day, bid: snap.bundleID)] = e
        }
        for (k, e) in byKey {
            upsertAppDaily(
                day: k.day,
                bundleID: k.bid,
                name: e.name,
                keystrokes: e.ks,
                leftClicks: e.lc,
                foreground: 0,
                context: context
            )
        }
    }

    /// `AppDailySummary` 的 (day, bundleID) upsert。各字段按 delta 累加;名字非空才覆盖。
    nonisolated private static func upsertAppDaily(
        day: Date,
        bundleID: String,
        name: String,
        keystrokes: Int,
        leftClicks: Int,
        foreground: Int,
        context: ModelContext
    ) {
        let bid = bundleID
        let predicate = #Predicate<AppDailySummary> { $0.day == day && $0.bundleID == bid }
        if let existing = (try? context.fetch(FetchDescriptor<AppDailySummary>(predicate: predicate)))?.first {
            existing.keystrokes += keystrokes
            existing.leftClicks += leftClicks
            existing.foregroundSeconds += foreground
            if !name.isEmpty { existing.displayName = name }
        } else {
            context.insert(AppDailySummary(
                day: day, bundleID: bundleID, displayName: name,
                keystrokes: keystrokes, leftClicks: leftClicks, foregroundSeconds: foreground
            ))
        }
    }

    /// Per-app 前台时间 upsert。`windows` 是 AppContextWatcher 攒下来的一段段
    /// (bundle, start, end)；按自然日累加到 AppDailySummary。
    /// Context 版与 per-app 击键共用同一 writer，避免两个 context 同时对
    /// `AppDailySummary` 做 read-modify-write 而丢增量。
    nonisolated static func ingestAppForeground(
        _ windows: [AppContextWatcher.ForegroundWindow],
        context: ModelContext
    ) {
        guard !windows.isEmpty else { return }
        let cal = Calendar.current
        struct DayKey: Hashable { let day: Date; let bid: String }
        var dailyForeground: [DayKey: (name: String, secs: Int)] = [:]
        for win in windows {
            // 按 5 秒桶切片
            let bucketSeconds = EventAggregator.bucketSeconds
            var cursor = EventAggregator.bucketStart(for: win.startedAt)
            let endAt = win.endedAt
            while cursor < endAt {
                let bucketEnd = cursor.addingTimeInterval(bucketSeconds)
                let overlapStart = max(cursor, win.startedAt)
                let overlapEnd = min(bucketEnd, endAt)
                let seconds = max(0, Int(overlapEnd.timeIntervalSince(overlapStart).rounded()))
                if seconds > 0 {
                    // F8(2026-06):**不再写 5s AppForegroundBucket**——它是纯写不读的死数据(界面只读已上卷的
                    // AppDailySummary)。仍保留 5s 切片:用于把秒数按桶起点正确归到
                    // 各自然日(跨午夜的前台段要分摊到两天),只是切完直接累加进 dailyForeground、不再落桶。
                    let dk = DayKey(day: cal.startOfDay(for: cursor), bid: win.bundleID)
                    var e = dailyForeground[dk] ?? (win.displayName, 0)
                    if !win.displayName.isEmpty { e.name = win.displayName }
                    e.secs += seconds
                    dailyForeground[dk] = e
                }
                cursor = bucketEnd
            }
        }
        // 同批前台秒数上卷到 AppDailySummary(只动 foregroundSeconds)。
        for (dk, e) in dailyForeground {
            upsertAppDaily(
                day: dk.day,
                bundleID: dk.bid,
                name: e.name,
                keystrokes: 0,
                leftClicks: 0,
                foreground: e.secs,
                context: context
            )
        }
    }

    /// 鼠标 5 秒桶 upsert。
    /// Context 版不在内部 save，供统一 5s flush batch 合批。
    nonisolated static func ingestMouse(
        _ snapshots: [EventAggregator.MouseSnapshot],
        context: ModelContext
    ) {
        guard !snapshots.isEmpty else { return }
        for snap in snapshots {
            let dk = snap.deviceKey
            let ts = snap.bucketStart
            let predicate = #Predicate<MouseBucket> {
                $0.deviceKey == dk && $0.timestamp == ts
            }
            let descriptor = FetchDescriptor<MouseBucket>(predicate: predicate)
            if let existing = (try? context.fetch(descriptor))?.first {
                existing.leftClicks += snap.leftClicks
                existing.rightClicks += snap.rightClicks
                existing.middleClicks += snap.middleClicks
                existing.scrollLines += snap.scrollLines
            } else {
                let rec = MouseBucket(
                    deviceKey: snap.deviceKey,
                    timestamp: snap.bucketStart,
                    leftClicks: snap.leftClicks,
                    rightClicks: snap.rightClicks,
                    middleClicks: snap.middleClicks,
                    scrollLines: snap.scrollLines
                )
                context.insert(rec)
            }
        }
        ingestMouseDaily(from: snapshots, context: context)
    }

    /// 鼠标 5s 桶按天上卷到 `MouseDailySummary`（跨设备，本就全聚到 `system.mouse`）。与
    /// `MouseBucket` upsert 同批 delta，逐日恒等。给 30 天点击/滚动趋势 + 七日鼠标基线用。
    nonisolated private static func ingestMouseDaily(
        from snapshots: [EventAggregator.MouseSnapshot],
        context: ModelContext
    ) {
        let cal = Calendar.current
        var byDay: [Date: (l: Int, r: Int, m: Int, s: Int)] = [:]
        for snap in snapshots {
            let day = cal.startOfDay(for: snap.bucketStart)
            var e = byDay[day] ?? (0, 0, 0, 0)
            e.l += snap.leftClicks; e.r += snap.rightClicks; e.m += snap.middleClicks; e.s += snap.scrollLines
            byDay[day] = e
        }
        for (day, e) in byDay {
            let predicate = #Predicate<MouseDailySummary> { $0.day == day }
            if let existing = (try? context.fetch(FetchDescriptor<MouseDailySummary>(predicate: predicate)))?.first {
                existing.leftClicks += e.l; existing.rightClicks += e.r
                existing.middleClicks += e.m; existing.scrollLines += e.s
            } else {
                context.insert(MouseDailySummary(
                    day: day, leftClicks: e.l, rightClicks: e.r, middleClicks: e.m, scrollLines: e.s
                ))
            }
        }
    }

    /// 鼠标点击热力图格子 upsert。按 (day, displayKey, gridX, gridY, button) 累加。
    /// 跟 ingestKeyDeltas 同策略：每个 day 一次 fetch，把当天所有格子拉进内存做 O(1) 合并，
    /// per-flush IO = O(distinctDays)（实际几乎永远 = 1）。
    /// Context 版不在内部 save，供统一 5s flush batch 合批。
    nonisolated static func ingestMouseClicks(
        _ snapshots: [EventAggregator.ClickCellSnapshot],
        context: ModelContext
    ) {
        guard !snapshots.isEmpty else { return }
        let grouped = Dictionary(grouping: snapshots, by: { $0.day })
        for (day, group) in grouped {
            let predicate = #Predicate<MouseClickCell> { $0.day == day }
            let descriptor = FetchDescriptor<MouseClickCell>(predicate: predicate)
            let existing = (try? context.fetch(descriptor)) ?? []
            var byCell: [String: MouseClickCell] = [:]
            for row in existing {
                byCell[Self.cellKey(display: row.displayKey, x: row.gridX, y: row.gridY, button: row.button)] = row
            }
            for snap in group {
                let k = Self.cellKey(display: snap.displayKey, x: snap.gridX, y: snap.gridY, button: snap.button)
                if let row = byCell[k] {
                    row.count += snap.delta
                } else {
                    let rec = MouseClickCell(
                        day: snap.day,
                        displayKey: snap.displayKey,
                        gridX: snap.gridX,
                        gridY: snap.gridY,
                        button: snap.button,
                        count: snap.delta
                    )
                    context.insert(rec)
                    byCell[k] = rec
                }
            }
        }
    }

    nonisolated private static func cellKey(display: String, x: Int, y: Int, button: Int) -> String {
        "\(display)|\(y)|\(x)|\(button)"
    }

    /// 把 IdleWatcher 攒下来的活跃 / 空闲秒按 day upsert 到 ActivityBucket。
    /// Context 版不在内部 save，供运行时 writer 合批。
    nonisolated static func ingestActivity(
        _ snapshots: [IdleWatcher.ActivitySnapshot],
        context: ModelContext
    ) {
        guard !snapshots.isEmpty else { return }
        for snap in snapshots where snap.activeSeconds > 0 || snap.idleSeconds > 0 {
            let day = snap.day
            let predicate = #Predicate<ActivityBucket> { $0.day == day }
            let descriptor = FetchDescriptor<ActivityBucket>(predicate: predicate)
            if let existing = (try? context.fetch(descriptor))?.first {
                existing.activeSeconds += snap.activeSeconds
                existing.idleSeconds += snap.idleSeconds
            } else {
                let rec = ActivityBucket(
                    day: snap.day,
                    activeSeconds: snap.activeSeconds,
                    idleSeconds: snap.idleSeconds
                )
                context.insert(rec)
            }
        }
    }

    enum EraseResult: Equatable { case unchanged, cleanupPending, erased }

    @discardableResult
    func eraseAll() -> EraseResult {
        let result = Self.eraseAll(context: writeContext, defaults: .standard, log: log)
        guard result != .unchanged else { return result }
        // 擦除删了所有行 → 文件满是 freelist 页;且一次性回收多半已 didReclaim、不会再触发。隐私擦除当即生效
        // (数据已删),但文件体积要回收:清掉这次擦除刚写下的大批历史变更 + 重新武装 vacuum,让下次启动把空库
        // VACUUM 缩回最小(VACUUM 必须早于 ModelContainer,搬不到此刻)。在 writeContext(@MainActor 串行)上跑,
        // 此刻无并发写,cutoff 取此刻安全且能连这次擦除的 churn 一起清掉。
        // writeContext(@MainActor 串行)此刻无并发写,cutoff 取此刻安全、且能连这次擦除的 churn 一起清掉。
        Self.pruneHistory(before: Date.now, on: writeContext, log: log)
        UserDefaults.standard.set(true, forKey: Self.pendingVacuumKey)
        UserDefaults.standard.set(false, forKey: Self.didReclaimKey)
        UserDefaults.standard.removeObject(forKey: Self.rollupWatermarkKey)   // 清理旧版本维护水位线
        UserDefaults.standard.removeObject(forKey: Self.modeRollupWatermarkKey)
        return result
    }

    @discardableResult
    static func eraseAll(
        context: ModelContext,
        defaults: UserDefaults,
        saveOperation: (ModelContext) throws -> Void = { try $0.save() },
        synchronizeOperation: @escaping (UserDefaults) -> Bool = { $0.synchronize() },
        log: Logger = Logger(subsystem: "com.ryekee.RuaKey", category: "DataStore")
    ) -> EraseResult {
        KeyboardIdentityStore.performJournaledErase(
            context: context,
            defaults: defaults,
            saveOperation: saveOperation,
            synchronizeOperation: synchronizeOperation
        ) {
            var ok = true
            func wipe<T: PersistentModel>(_ type: T.Type) {
                do {
                    for model in try context.fetch(FetchDescriptor<T>()) {
                        context.delete(model)
                    }
                }
                catch {
                    ok = false
                    log.error("eraseAll: failed to delete \(String(describing: type)): \(error.localizedDescription)")
                }
            }
            wipe(StatisticalDayRecord.self)
            wipe(DayCoverageRecord.self)
            wipe(TimeContextRecord.self)
            wipe(TimeMigrationState.self)
            wipe(TimeEpochState.self)
            wipe(TimeTransitionRecord.self)
            wipe(ProcessedBatchReceipt.self)
            wipe(KeystrokeBucket.self)
            wipe(DailySummary.self)
            wipe(DeviceDailySummary.self)
            wipe(MouseDailySummary.self)
            wipe(AppDailySummary.self)
            wipe(DailyModeSummary.self)
            wipe(ModifierComboRecord.self)
            wipe(KeyPressCount.self)
            wipe(ActivityBucket.self)
            wipe(MouseBucket.self)
            wipe(MouseClickCell.self)
            wipe(AppKeystrokeBucket.self)
            wipe(AppForegroundBucket.self)
            wipe(BootEvent.self)
            wipe(KeyboardIdentityMember.self)
            wipe(KeyboardIdentity.self)
            wipe(KeyboardRecord.self)
            return ok
        }
    }

    // MARK: - 分层保留(>90 天的 5s 桶上卷成小时桶)

    /// 5s 桶保留窗口(天)。窗口外的 `KeystrokeBucket` / `AppKeystrokeBucket` / `MouseBucket`
    /// 由维护上卷成**小时桶**(同表、timestamp 落到小时起点):表体积收缩约两个数量级,
    /// `.all`/宽窗口扫描的行数永远有界、不再随历史线性膨胀。隐私上只**减少**时序粒度
    /// (5s → 1h),类别/设备维度不变,是原数据的真子集(§0 口径不破)。代价:超过窗口的
    /// 老日子失去 5s 级派生(单日速度曲线/Peak 时刻降级为小时粒度或留空)——它们的 peak
    /// 已冻结在 `DailySummary.peakKPM`,按天/按小时的图(年历/punchcard/hourly)不受影响。
    nonisolated static let bucketRetentionDays = 90
    /// 旧维护路径的持久化水位线。擦除数据时仍清理旧版本遗留的偏好。
    nonisolated private static let rollupWatermarkKey = "bucketRollupDoneThrough_v1"

    /// 旧模式汇总水位线，擦除数据时清理。
    nonisolated private static let modeRollupWatermarkKey = "modeRollupDoneThrough_v1"

    // MARK: - Maintenance（库瘦身：持久历史清理 + 前台桶保留窗口 + 磁盘回收）

    private static let pendingVacuumKey = "pendingStoreVacuum_v1"
    private static let didReclaimKey = "didReclaimStore_v1"

    /// 擦除数据后清理 `cutoff` 之前的持久历史事务。
    nonisolated private static func pruneHistory(before cutoff: Date, on ctx: ModelContext, log: Logger) {
        do {
            var d = HistoryDescriptor<DefaultHistoryTransaction>()
            d.predicate = #Predicate { $0.timestamp < cutoff }
            try ctx.deleteHistory(d)
        } catch {
            log.error("pruneHistory failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 在 SwiftData 打开库**之前**（进程刚起、独占访问）调用：先 checkpoint WAL，读 freelist 判断是否值得回收，
    /// 值得才 VACUUM 重写成紧凑文件，把 prune 释放的页缩还系统。SwiftData/Core Data 不暴露 VACUUM，故走裸
    /// SQLite3（其 modulemap 自带 `link "sqlite3"`，无需改 project.yml）。失败非致命——只记日志，照常打开库。
    /// **freelist 门控**：VACUUM 全量重写文件、且只能在主线程跑（必须早于 `ModelContainer`，搬不走），所以只有
    /// 真有可观碎页时才值得这一下停顿——库小/碎页少时直接跳过，不为「没什么可回收」的库白卡一下启动。这也兜住
    /// 旧版本维护可能在没真正删东西时也置了 flag 的情况。VACUUM 自身原子（临时文件 + 日志），中断不损库。
    /// 回收结果:`.reclaimed`=真做了 VACUUM;`.skipped`=没什么可回收(库不存在/碎页 < 阈值);
    /// `.failed`=checkpoint 或 VACUUM 出错(磁盘满/被占)。调用方据此决定是否「落定一次性回收」还是下次重试。
    private enum VacuumResult { case reclaimed, skipped, failed }

    private static func vacuumStore(at url: URL) -> VacuumResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .skipped }   // flag 理论上只在库存在时置,防御性兜底
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            return .failed
        }
        defer { sqlite3_close(db) }
        // 先 checkpoint:把 WAL 里已提交的删除并回主库,freelist_count 才反映真实可回收页。失败(BUSY/被占)→
        // freelist 会被低报、不该当「没东西可回收」糊弄过去 → 返回 .failed 让下次启动重试,绝不静默置 didReclaim。
        guard sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK else { return .failed }
        // < ~4MB(1024 页 × 4KB)的碎页不值得为它在主线程全量 VACUUM;历史膨胀回收时 freelist 远超此值。
        guard intPragma(db, "PRAGMA freelist_count;") >= 1024 else { return .skipped }
        return sqlite3_exec(db, "VACUUM;", nil, nil, nil) == SQLITE_OK ? .reclaimed : .failed
    }

    /// 读一个返回单行单列整数的 PRAGMA（如 `freelist_count`）。失败返回 -1。
    private static func intPragma(_ db: OpaquePointer, _ sql: String) -> Int64 {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : -1
    }
}
