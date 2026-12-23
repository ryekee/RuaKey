// 快照管线:DaySnapshot 构建/套用/缓存、周期刷新、Rhythm/Fingerprint/Records(从 AppState.swift 机械拆出,行为零变化;private→internal 的放宽仅为跨文件 extension 访问)。
import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftData
import UserNotifications

extension AppState {
    /// 一个历史日的全部 date-dependent 派生字段(date-invariant 的 lifetimeTotal /
    /// monthlyHistory12 等不入缓存,切日期时本就不需要重算)。Sendable —— 可由后台
    /// `@ModelActor` 算好后越过 actor 边界回主线程套用(见 `applySelectedDate`)。
    struct DaySnapshot: Sendable {
        let dailyTotals: DailyTotals
        let breakdown: [KeyboardBreakdown]
        let combosTop: [ComboTop]
        let weeklyAverage: Int
        let appTimeline: AppTimelineSeries
        let kpmActivity: KPMActivitySeries
        let hourlyTotals: [Int]
        let peakKPM: Int
        let forwardDeletes: Int
        let peakMoment: PeakMoment?
        let sevenDayTotal: Int
        let thirtyDayTotal: Int
        let dailyHistory7: [DailyCount]
        let peakKPMHistory7: [DailyCount]
        let dailyHistory30: [DailyCount]
        let yearHeatmap: [DailyCount]
        let peakDay: DailyCount?
        let combosTrends: [String: [DailyCount]]
        let devicesHistory: [String: [DailyCount]]
        // ⚠️ 鼠标窗口字段(totals/热力图/30d 趋势)与设备窗口统计(breakdown/画像)**不在快照里**——
        // 它们各只被 Mouse / Keyboards 一页消费,却在 .all 档要全表扫 MouseClickCell(~1s)/
        // KeystrokeBucket(~2s),放快照里 = 每次切日期/60s 刷新都白付。改为进页惰性 + 窗口缓存,
        // 见 refreshMouseSnapshot / refreshDeviceWindow。
        let keyHeatmap: [KeyCount]
        let activeTimeToday: TimeInterval
        let idleTimeToday: TimeInterval
        let appsToday: [AppShare]
        // 菜单栏固定按「今天」展示，不跟主窗口 viewRange 走；今天快照顺手带回这组
        // day-only 值，避免启动/跨日后再在 MainActor 同步扫一次数据库。
        let menuLeftClicks: Int
        let menuRightClicks: Int
        let menuMiddleClicks: Int
        let menuAppsToday: [AppShare]
        let menuKeyHeatmap: [KeyCount]
        // Balance 页(type vs click)。
        let modeDay: ModeDay
        let modeTrend: [ModeTrendDay]
        let modeApps: [ModeAppRow]
        let peakKPMAvg7: Double
        let deleteRateAvg7: Double
        let heatTotalAvg7: Double
        let heatDistinctAvg7: Double
        let heatTopAvg7: Double
        let mouseLeftAvg7: Double
        let mouseRightAvg7: Double
        let mouseMiddleAvg7: Double
        let mouseScrollAvg7: Double
        let activeAvg7: Double
        let idleAvg7: Double
        // Dashboard ▸ Records 全历史成就(不随 selectedDate,但在快照里一并算)。
        let peakKPMRecord: PeakKPMRecord?
        let bestDeleteRateRecord: DeleteRateRecord?
        // 快照归属日(startOfDay)+ confetti 基线(前 6 日单日最高)。基线随快照原子落地,
        // evaluateConfetti 按 day == 今天 判断基线是否可用——午夜后旧基线不再有资格触发,
        // 取代了旧的「rollover 时主线程立刻同步重算基线」补丁。
        let visibleDayID: UUID?
        let clock: CapturedClock
        let dayStartInstant: Date
        let dayEndInstant: Date
        let coverageIncomplete: Bool
        let day: Date
        let priorMaxTotal7: Int
        let priorMaxPeak7: Int
    }

    /// 算一天 `DaySnapshot` 所需的全部输入（Sendable，可传进后台 actor）。
    struct SnapshotParams: Sendable {
        let date: Date
        let isToday: Bool
        let todayLivePeak: Int
        let viewRange: ViewRange
        let combosLimit: Int
        let combosExcludeShiftOnly: Bool
        let now: Date
        let deleteRateMode: DeleteRateMode
        let keyboardIdentitySnapshot: KeyboardIdentitySnapshot
    }

    /// 纯函数：给定 context + 参数，算出一天的全部 date-dependent 派生字段(含七日基线 /
    /// confetti 基线 / Records / 窗口设备统计)。这是 date-dependent 计算的**唯一实现**——
    /// 切日期、60s 定时刷、口径变化都经 `rebuildDaySnapshot` 走到这里(旧的主线程同步副本
    /// 已删)。无副作用、nonisolated:在后台 `SnapshotActor` 的 context 上跑。peakKPM 的 DB
    /// 回填、invariants、milestone/confetti 评估不在这里(分别在套用回调 / refreshInvariants / hot 路径)。
    nonisolated static func buildDaySnapshot(context: ModelContext, params: SnapshotParams) -> DaySnapshot {
        let cal = TimeQueryContext.calendar(context)
        let date = params.date
        let buckets = StatsQueries.todayBuckets(context: context, day: date)
        let dailyTotals = StatsQueries.dailyTotals(context: context, day: date)
        // 所看日的 ⌦ 计数(读 DailySummary.forwardDeletes)——配 dailyTotals.backspaces 出 Delete Rate。
        let dayStart = cal.startOfDay(for: date)
        let fwdDesc = FetchDescriptor<DailySummary>(predicate: #Predicate { $0.day == dayStart })
        let summaryRows = (try? context.fetch(fwdDesc)) ?? []
        let forwardDeletes = summaryRows.reduce(0) { $0 + $1.forwardDeletes }
        let keyboards = (try? context.fetch(FetchDescriptor<KeyboardRecord>())) ?? []
        let breakdown = StatsQueries.breakdown(
            buckets: buckets, keyboards: keyboards,
            identitySnapshot: params.keyboardIdentitySnapshot
        )
        let combosTop = StatsQueries.combosTop(context: context, day: date,
                                               limit: max(params.combosLimit, 25),
                                               excludeShiftOnly: params.combosExcludeShiftOnly)
        let appTimeline = StatsQueries.appTimeline(context: context, day: date)
        let kpmActivity = StatsQueries.kpmActivitySeries(buckets: buckets)
        let hourlyTotals = StatsQueries.hourlyTotals(buckets: buckets, context: context)
        // 存的 DailySummary.peakKPM 是 live 实测口径(单调只升),桶重建可比它低 ~30%(3.8s 窗 vs
        // 5s 均匀化)——不取 max 的话历史日的 Peak KPM 卡会低于同屏 GOAL/Records 读的存值,
        // 今天中途重启 app(todayLivePeak 归零)读数也会回落。
        let peakKPM = max(StatsQueries.peakKPM(speedSeries: kpmActivity.burst),
                          params.isToday ? params.todayLivePeak : 0,
                          summaryRows.map(\.peakKPM).max() ?? 0)
        let peakMoment = StatsQueries.peakMoment(context: context, series: kpmActivity.burst)
        let dailyHistory7 = StatsQueries.dailyHistory(context: context, days: 7, endingAt: date)
        let peakKPMHistory7 = StatsQueries.peakKPMHistory(context: context, days: 7, endingAt: date)
        let dailyHistory30 = StatsQueries.dailyHistory(context: context, days: 30, endingAt: date)
        let sevenDayTotal = dailyHistory7.reduce(0) { $0 + $1.count }
        let thirtyDayTotal = dailyHistory30.reduce(0) { $0 + $1.count }
        let weeklyAverage = sevenDayTotal / max(1, dailyHistory7.count)
        let yearHeatmap = StatsQueries.yearHeatmap(context: context, endingAt: date)
        let peakDay = StatsQueries.peakDay(history: yearHeatmap)
        var combosTrends: [String: [DailyCount]] = [:]
        let trendLabels = dailyHistory30.map(\.day)
        for combo in combosTop.prefix(params.combosLimit) {
            combosTrends[combo.id] = StatsQueries.combosTrend(context: context, modifiers: combo.modifiers,
                                                              baseKey: combo.baseKey, labels: trendLabels, calendar: cal)
        }
        let devicesHistory = StatsQueries.dailyHistoryByDevice(
            context: context, days: 30, endingAt: date,
            identitySnapshot: params.keyboardIdentitySnapshot
        )
        let keyHeatmap = Self.keyHeatmap(range: params.viewRange, date: date, context: context)
        // 窗口聚合字段(Apps tab + 活跃时长)——按 viewRange 在 date 上的窗口取数。
        // Mouse / Keyboards 的窗口统计不在这里算(见 DaySnapshot 头注)。
        let win = params.viewRange.window(anchor: date, calendar: cal)
        let activity = StatsQueries.activityTotalsRange(context: context, from: win.start, to: win.end)
        let appsToday = StatsQueries.appSharesRange(context: context, from: win.start, to: win.end)
        let menuMouse = params.isToday ? StatsQueries.mouseTotals(context: context, day: dayStart) : .init()
        let menuDayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let menuAppsToday = params.isToday
            ? (params.viewRange == .day
                ? appsToday
                : StatsQueries.appSharesRange(context: context, from: dayStart, to: menuDayEnd))
            : []
        let menuKeyHeatmap = params.isToday
            ? (params.viewRange == .day ? keyHeatmap : StatsQueries.keyHeatmap(context: context, day: dayStart))
            : []
        // Balance:当日逐槽分类(复用已取的当天键盘桶)+ 90 天趋势(读 DailyModeSummary,今天用
        // 现算值替换末项——表里只有已结束的日子)+ 30 天 per-app 指纹(固定窗口,不随 viewRange)。
        let modeDay = StatsQueries.modeDay(context: context, day: date, kbBuckets: buckets)
        var modeTrend = StatsQueries.modeTrend(context: context, days: 90, endingAt: date)
        if params.isToday, let index = modeTrend.firstIndex(where: { $0.day == dayStart }) {
            modeTrend[index] = ModeTrendDay(
                day: dayStart, typingSeconds: modeDay.typingSeconds,
                pointingSeconds: modeDay.pointingSeconds, mixedSeconds: modeDay.mixedSeconds)
        }
        let modeAppsStart = cal.date(byAdding: .day, value: -29, to: dayStart) ?? dayStart
        let modeAppsEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let modeApps = StatsQueries.modeApps(context: context, from: modeAppsStart, to: modeAppsEnd)
        // 七日基线(priorEnd = date - 1)——对应 refreshBaselines(priorMax 不入 DaySnapshot,故略)。
        let priorEnd = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: date)) ?? date
        let peaks = StatsQueries.peakKPMHistory(context: context, days: 7, endingAt: priorEnd)
        let peakKPMAvg7 = StatsQueries.avgNonEmpty(peaks.map(\.count))
        let rates = StatsQueries.deleteRates(context: context, days: 7, endingAt: priorEnd, mode: params.deleteRateMode)
        let deleteRateAvg7 = rates.isEmpty ? 0 : rates.reduce(0, +) / Double(rates.count)
        let keyStats = StatsQueries.keyDailyStats(context: context, days: 7, endingAt: priorEnd)
        let heatTotalAvg7 = StatsQueries.avgNonEmpty(keyStats.map(\.total))
        let heatDistinctAvg7 = StatsQueries.avgNonEmpty(keyStats.map(\.distinct))
        let heatTopAvg7 = StatsQueries.avgNonEmpty(keyStats.map(\.topCount))
        let mouse = StatsQueries.mouseDailyBreakdown(context: context, days: 7, endingAt: priorEnd)
        let mouseLeftAvg7 = StatsQueries.avgNonEmpty(mouse.map(\.left))
        let mouseRightAvg7 = StatsQueries.avgNonEmpty(mouse.map(\.right))
        let mouseMiddleAvg7 = StatsQueries.avgNonEmpty(mouse.map(\.middle))
        let mouseScrollAvg7 = StatsQueries.avgNonEmpty(mouse.map(\.scroll))
        let act = StatsQueries.activityHistory(context: context, days: 7, endingAt: priorEnd)
        let activeAvg7 = StatsQueries.avgNonEmpty(act.map(\.active))
        let idleAvg7 = StatsQueries.avgNonEmpty(act.map(\.idle))
        // Confetti 基线:date 之前 6 日的单日最高(总数 / Peak KPM)。
        let priorMaxTotal7 = StatsQueries.dailyHistory(context: context, days: 6, endingAt: priorEnd).map(\.count).max() ?? 0
        let priorMaxPeak7 = StatsQueries.peakKPMHistory(context: context, days: 6, endingAt: priorEnd).map(\.count).max() ?? 0
        // Records(全历史成就,不依赖 selectedDate)。
        let peakKPMRecord = StatsQueries.peakKPMRecord(context: context)
        let bestDeleteRateRecord = StatsQueries.bestDeleteRateRecord(context: context, mode: params.deleteRateMode)
        let ledger = ((try? context.fetch(FetchDescriptor<StatisticalDayRecord>())) ?? []).filter { $0.label == dayStart }
        let dayIDs = Set(ledger.map(\.dayID))
        let coverage = ((try? context.fetch(FetchDescriptor<DayCoverageRecord>())) ?? []).contains { dayIDs.contains($0.dayID) && $0.status != "complete" }
        let epoch = (try? context.fetch(FetchDescriptor<TimeEpochState>()))?.first
        let tracker = epoch?.trackerData.flatMap { try? JSONDecoder().decode(DayTrackerState.self, from: $0) }
        let physicalStart = ledger.map(\.openedAt).min() ?? dayStart
        let physicalEnd = ledger.map { $0.endedAt ?? tracker?.nextBoundary ?? params.now }.max() ?? cal.date(byAdding: .day, value: 1, to: dayStart)!
        return DaySnapshot(
            dailyTotals: dailyTotals, breakdown: breakdown, combosTop: combosTop,
            weeklyAverage: weeklyAverage, appTimeline: appTimeline, kpmActivity: kpmActivity, hourlyTotals: hourlyTotals,
            peakKPM: peakKPM, forwardDeletes: forwardDeletes, peakMoment: peakMoment, sevenDayTotal: sevenDayTotal, thirtyDayTotal: thirtyDayTotal,
            dailyHistory7: dailyHistory7, peakKPMHistory7: peakKPMHistory7, dailyHistory30: dailyHistory30, yearHeatmap: yearHeatmap,
            peakDay: peakDay,
            combosTrends: combosTrends, devicesHistory: devicesHistory, keyHeatmap: keyHeatmap,
            activeTimeToday: activity.activeTime, idleTimeToday: activity.idleTime,
            appsToday: appsToday,
            menuLeftClicks: menuMouse.leftClicks, menuRightClicks: menuMouse.rightClicks,
            menuMiddleClicks: menuMouse.middleClicks, menuAppsToday: menuAppsToday,
            menuKeyHeatmap: menuKeyHeatmap,
            modeDay: modeDay, modeTrend: modeTrend, modeApps: modeApps,
            peakKPMAvg7: peakKPMAvg7, deleteRateAvg7: deleteRateAvg7, heatTotalAvg7: heatTotalAvg7,
            heatDistinctAvg7: heatDistinctAvg7, heatTopAvg7: heatTopAvg7,
            mouseLeftAvg7: mouseLeftAvg7, mouseRightAvg7: mouseRightAvg7,
            mouseMiddleAvg7: mouseMiddleAvg7, mouseScrollAvg7: mouseScrollAvg7,
            activeAvg7: activeAvg7, idleAvg7: idleAvg7,
            peakKPMRecord: peakKPMRecord, bestDeleteRateRecord: bestDeleteRateRecord,
            visibleDayID: ledger.min(by: { $0.sequence < $1.sequence })?.dayID, clock: CapturedClock.read(context), dayStartInstant: physicalStart, dayEndInstant: physicalEnd, coverageIncomplete: coverage,
            day: dayStart, priorMaxTotal7: priorMaxTotal7, priorMaxPeak7: priorMaxPeak7
        )
    }

    /// `fetchKeyHeatmap` 的 nonisolated 版（按 `range` 在 `date` 所在窗口聚合：day=当天、
    /// week/month=自然周/月、all=全历史）。
    nonisolated fileprivate static func keyHeatmap(range: ViewRange, date: Date, context: ModelContext) -> [KeyCount] {
        if range == .day {
            return StatsQueries.keyHeatmap(context: context, day: date)
        }
        let w = range.window(anchor: date, calendar: TimeQueryContext.calendar(context))
        return StatsQueries.keyHeatmapRange(context: context, from: w.start, to: w.end)
    }

    /// 把 selectedDate 移动 ±N 天，但永远不超过今天。
    func stepDate(by days: Int) {
        let cal = statisticalCalendar
        guard let next = cal.date(byAdding: .day, value: days, to: selectedDate) else { return }
        applySelectedDate(min(cal.startOfDay(for: next), latestSelectableDay))
    }

    func goToToday() {
        applySelectedDate(statisticalToday)
    }

    func setSelectedDate(_ date: Date) {
        let cal = statisticalCalendar
        applySelectedDate(min(cal.startOfDay(for: date), latestSelectableDay))
    }

    /// 按当前 range 单位(天/周/月)步进锚点;向未来不超过「含今天的那个周期」。all 不步进。
    func stepRange(by direction: Int, range: ViewRange) {
        guard range != .all, direction < 0 || canStepForward(range: range) else { return }
        setSelectedDate(range.step(selectedDate, by: direction, calendar: statisticalCalendar))
    }

    func canStepForward(range: ViewRange) -> Bool {
        let cal = statisticalCalendar
        return range.window(anchor: selectedDate, calendar: cal).start
            < range.window(anchor: latestSelectableDay, calendar: cal).start
    }

    /// 当前 range 下 selectedDate 是否落在「含今天的周期」内(决定 ▶ 禁用 / This-period pill 显隐)。
    func isViewingCurrentPeriod(range: ViewRange) -> Bool {
        let today = statisticalToday
        return range.window(anchor: selectedDate, calendar: statisticalCalendar).start == range.window(anchor: today, calendar: statisticalCalendar).start
    }

    /// 切日期/切 range 入口:设 selectedDate,戳窗口化页面(fingerprint/rhythm,仅可见时),
    /// 再重建 DaySnapshot。**周期性刷新别走这里** —— 走 `rebuildDaySnapshot()`:窗口没变时
    /// 反复戳 fingerprint 会让 .all 档每次白扫一遍全库桶(它对含今天的窗口只有 10s 节流)。
    func applySelectedDate(_ day: Date) {
        selectedDate = day
        // Range/date change → recompute the windowed fingerprint when it's the visible page (Dashboard
        // reads app.fingerprint for its WORDS estimate, so keep it fresh there too). Off-main.
        if mainSelection == "fingerprint" || mainSelection == "dashboard" {
            fingerprintWindowKey = ""             // force recompute for the new window
            refreshFingerprint()
        }
        // Same treatment for Rhythm — kick its windowed section off CONCURRENTLY (not after the heavy day
        // snapshot, which would make range/date switching lag). Cached per window → revisits are instant.
        if mainSelection == "rhythm" {
            refreshHistorySection()
        }
        // Mouse / Keyboards 的窗口统计不在 DaySnapshot 里(见其头注),可见时随日期/range 变化重算。
        if mainSelection == "mouse" { refreshMouseSnapshot() }
        if mainSelection == "sources" { refreshDeviceWindow() }
        rebuildDaySnapshot()
    }

    /// 重建当前 selectedDate 的 DaySnapshot(date-dependent 全字段的**唯一**计算路径:切日期、
    /// 60s 定时刷、口径变化都走这里;同步版 refreshSnapshots 的重复实现已删)。历史日命中缓存
    /// 秒切;否则后台 `SnapshotActor` 算完回主线程套用(历史日入缓存,今天不缓存——数据在变)。
    /// 期间又切了日期/range(gen / selectedDate 变了)就丢弃旧结果。
    func rebuildDaySnapshot() {
        guard timeReady else { return }
        let day = selectedDate
        let today = statisticalToday
        snapshotGeneration &+= 1                  // 作废任何在途的后台快照
        let gen = snapshotGeneration
        let isToday = day == today
        if !isToday, let cached = dayCache[dayCacheIdentity(day)] {
            applyDaySnapshot(cached)              // 历史日命中缓存,秒切
            return
        }
        let params = SnapshotParams(
            date: day, isToday: isToday, todayLivePeak: isToday ? todayLivePeak : 0,
            viewRange: viewRange, combosLimit: combosLimit,
            combosExcludeShiftOnly: combosExcludeShiftOnly, now: .now,
            deleteRateMode: deleteRateMode,
            keyboardIdentitySnapshot: keyboardIdentitySnapshot
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            // 运行期写入已移到独立 writer；快照是 write-after-read 路径，先跨过当前写屏障。
            let writeGen = self.runtimeWriteGeneration
            let pending = self.pendingRuntimeWrite
            await pending?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            guard gen == self.snapshotGeneration, self.selectedDate == day else { return }
            if isToday, writeGen != self.runtimeWriteGeneration {
                self.rebuildDaySnapshot()
                return
            }
            let snap = await self.snapshotActor.build(params)
            guard gen == self.snapshotGeneration, self.selectedDate == day else { return }
            if isToday, writeGen != self.runtimeWriteGeneration {
                // 计算期间来了新写入（包括 activity / foreground 与 keyboardTotal=0 的批次）；
                // 旧快照不能覆盖较新的 UI，跨过最新 writer 后重算一次即可。
                self.rebuildDaySnapshot()
                return
            }
            self.applyDaySnapshot(snap)
            self.enqueueRuntimeWrite { writer in
                _ = await writer.setDailyPeakKPM(day: day, peakKPM: snap.peakKPM)
            }
            if !isToday {
                let identity = self.dayCacheIdentity(day)
                if self.dayCache[identity] == nil { self.dayCacheOrder.append(identity) }
                self.dayCache[identity] = snap
                while self.dayCacheOrder.count > Self.derivedCacheLimit {
                    self.dayCache.removeValue(forKey: self.dayCacheOrder.removeFirst())
                }
            }
        }
    }

    func invalidateDayCache() { dayCache.removeAll(); dayCacheOrder.removeAll() }

    /// 用户触发的 Identity 重载路径：失败必须抛出，且在成功取得新 value snapshot 前不改现有 UI。
    /// Settings 在 Identity 写成功后调用这里，写后刷新不依赖下一次 HID event。
    func reloadKeyboardIdentities() async throws {
        let pending = pendingRuntimeWrite
        let loadedSnapshot = try await Self.loadKeyboardIdentitySnapshot(
            after: pending,
            from: keyboardIdentityStore
        )
        let loadedSoundTokens = keyboardIdentityStore.selectedSoundTokens()
        let container = DataStore.shared.container
        let loadedRawTotals = await Task.detached(priority: .userInitiated) {
            StatsQueries.rawDeviceLifetimeTotals(context: ModelContext(container))
        }.value

        keyboardIdentitySnapshot = loadedSnapshot
        configureBrief()
        rawKeyboardLifetimeTotals = Self.mergeReloadedRawKeyboardLifetimeTotals(
            current: rawKeyboardLifetimeTotals,
            queried: loadedRawTotals
        )
        invalidateDayCache()
        recordsGeneration &+= 1
        invalidateDeviceWindowCache()
        applySelectedDate(selectedDate)
        refreshDeviceWindow()
        if mainSelection == "records" { refreshRecords() }
        // 放最后：Identity snapshot 与所有设备派生缓存已经切到同一代，再把逻辑 Sound tokens 重推。
        typingSoundScopedDevices = loadedSoundTokens
    }

    static func loadKeyboardIdentitySnapshot(
        after pendingWrite: Task<Void, Never>?,
        from store: KeyboardIdentityStore
    ) async throws -> KeyboardIdentitySnapshot {
        await pendingWrite?.value
        return try store.snapshot()
    }

    nonisolated static func mergeReloadedRawKeyboardLifetimeTotals(
        current: [String: Int],
        queried: [String: Int]
    ) -> [String: Int] {
        var merged = current
        for (deviceKey, total) in queried {
            merged[deviceKey] = max(merged[deviceKey] ?? 0, total)
        }
        return merged
    }

    /// Fingerprint 窗口缓存作废 + 作废在途计算 + 让下一次 refreshFingerprint 必然重算。
    func invalidateFingerprintCache() {
        fingerprintComputedAt = nil   // 让当前窗口节流失效,下次必重算
        fingerprintCache.removeAll()
        fingerprintCacheOrder.removeAll()
        fingerprintWindowKey = ""
        fingerprintInFlightKey = ""
        fingerprintGeneration &+= 1
        if mainSelection == "fingerprint" || mainSelection == "dashboard" { refreshFingerprint() }
    }

    private func applyDaySnapshot(_ s: DaySnapshot) {
        if let id = s.visibleDayID { visibleDayIDs[s.day] = id }
        capturedClock = s.clock
        selectedDayStartInstant = s.dayStartInstant
        selectedDayEndInstant = s.dayEndInstant
        selectedDayCoverageIncomplete = s.coverageIncomplete
        let isTodaySnapshot = s.day == statisticalToday
        let mirrorTotalBeforeApply = todayFlushedTotal
        if isTodaySnapshot {
            // HUD / 菜单栏恒为今天。所有值在后台 actor 中取好；单调字段用 max，避免快照
            // 计算期间到达的新 5s 增量被较旧结果压回去。
            todayFlushedTotal = max(todayFlushedTotal, s.dailyTotals.total)
            todayDBPeak = max(todayDBPeak, s.peakKPM)
            todayPriorMaxTotal7 = s.priorMaxTotal7
            todayPriorMaxPeak7 = s.priorMaxPeak7

            var menu = menuToday
            if s.dailyTotals.total >= menu.total {
                menu.total = s.dailyTotals.total
                menu.deleteRate = s.dailyTotals.deleteRate(
                    forwardDeletes: s.forwardDeletes,
                    mode: deleteRateMode
                )
                menu.breakdown = s.breakdown
                menu.combosTop = Array(s.combosTop.prefix(25))
                menu.appsToday = s.menuAppsToday
                menu.keyHeatmap = s.menuKeyHeatmap
            }
            menu.peakKPM = max(menu.peakKPM, s.peakKPM)
            menu.leftClicks = max(menu.leftClicks, s.menuLeftClicks)
            menu.rightClicks = max(menu.rightClicks, s.menuRightClicks)
            menu.middleClicks = max(menu.middleClicks, s.menuMiddleClicks)
            menuToday = menu

            // 若计算期间已有新键进入 UI，而这份快照还没包含它，不能把主窗口的增量字段
            // 整体回退；下一次 60s 校准会在写屏障后补齐复杂图表。
            if s.dailyTotals.total < mirrorTotalBeforeApply { return }
        }
        dailyTotals = s.dailyTotals; breakdown = s.breakdown; combosTop = s.combosTop
        weeklyAverage = s.weeklyAverage; appTimeline = s.appTimeline; kpmActivity = s.kpmActivity; hourlyTotals = s.hourlyTotals
        peakKPM = s.peakKPM; forwardDeletes = s.forwardDeletes; peakMoment = s.peakMoment; sevenDayTotal = s.sevenDayTotal; thirtyDayTotal = s.thirtyDayTotal
        peakKPMRecord = s.peakKPMRecord; bestDeleteRateRecord = s.bestDeleteRateRecord
        dailyHistory7 = s.dailyHistory7; peakKPMHistory7 = s.peakKPMHistory7; dailyHistory30 = s.dailyHistory30; yearHeatmap = s.yearHeatmap
        peakDay = s.peakDay
        combosTrends = s.combosTrends; devicesHistory = s.devicesHistory; keyHeatmap = s.keyHeatmap
        activeTimeToday = s.activeTimeToday; idleTimeToday = s.idleTimeToday
        appsToday = s.appsToday
        modeDay = s.modeDay; modeTrend = s.modeTrend; modeApps = s.modeApps
        peakKPMAvg7 = s.peakKPMAvg7; deleteRateAvg7 = s.deleteRateAvg7; heatTotalAvg7 = s.heatTotalAvg7
        heatDistinctAvg7 = s.heatDistinctAvg7; heatTopAvg7 = s.heatTopAvg7
        mouseLeftAvg7 = s.mouseLeftAvg7; mouseRightAvg7 = s.mouseRightAvg7
        mouseMiddleAvg7 = s.mouseMiddleAvg7; mouseScrollAvg7 = s.mouseScrollAvg7
        activeAvg7 = s.activeAvg7; idleAvg7 = s.idleAvg7
        // Confetti 基线随快照原子落地,并记下归属日(evaluateConfetti 的资格判断)。
        priorMaxTotal7 = s.priorMaxTotal7; priorMaxPeak7 = s.priorMaxPeak7
        baselinesForDay = s.day
        // RHYTHM 区段不在这里重算——applySelectedDate 在调本函数前已按 mainSelection 门控触发过
        // refreshHistorySection(这里再调一次 = 双倍全窗口桶扫,且非 Rhythm 页时纯属浪费)。
    }

    /// RHYTHM 一屏的全部窗口聚合(punch-card / hour / weekday / active-time / keys-over-time),
    /// 跨 actor 边界一次性带回。
    struct RhythmSection: Sendable {
        let weekday: [Int]
        let hourly: [Int]
        let punchcard: [[Int]]
        let activeSeconds: Int
        let idleSeconds: Int
        let activeTrend: [DailyCount]
        let dailyKeys: [DailyCount]
        let ridge: [StatsQueries.DayHours]   // 当前窗口末尾 7 天逐时,给脊线图
    }

    /// Rhythm 窗口缓存作废 + 作废在途计算 + 让下一次必然重算。
    func invalidateRhythmCache() {
        rhythmSectionCache.removeAll()
        rhythmSectionCacheOrder.removeAll()
        rhythmWindowKey = ""
        rhythmGeneration &+= 1
        if mainSelection == "rhythm" { refreshHistorySection() }
    }

    private func applyRhythmSection(_ s: RhythmSection) {
        historyWeekday = s.weekday
        historyHourly = s.hourly
        punchcard = s.punchcard
        rhythmActiveSeconds = s.activeSeconds
        rhythmIdleSeconds = s.idleSeconds
        rhythmActiveTrend = s.activeTrend
        rhythmDaily = s.dailyKeys
        rhythmRidge = s.ridge
    }

    /// 按顶部 viewRange/selectedDate 窗口重算 RHYTHM 区段。全部 off-main(All/Month 扫宽窗口桶,放主线程会卡),
    /// 完成回主线程套用;期间又切窗口则丢弃。**按窗口缓存**(非当前窗口),来回切 Day/Week/Month/All 秒回。
    func refreshHistorySection() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            self.refreshHistorySectionNow()
        }
    }

    private func refreshHistorySectionNow() {
        let cal = statisticalCalendar
        let today = statisticalToday
        let win = viewRange.window(anchor: selectedDate, calendar: statisticalCalendar)
        let key = "\(win.start.timeIntervalSince1970)|\(win.end.timeIntervalSince1970)"
        let isCurrent = win.start <= today && today < win.end   // 含今天的窗口 = live,不吃/不存缓存
        if !isCurrent, let cached = rhythmSectionCache[key] {    // 历史窗口命中 → 秒切
            applyRhythmSection(cached)
            rhythmWindowKey = key
            return
        }
        // trend / keys-over-time 的日跨度:.all 用 lifetimeFirstDay 兜底(window 的 distantPast 会撑出天文数字的天数)。
        let isAll = viewRange == .all
        let trendStart = isAll ? (lifetimeFirstDay ?? today) : win.start
        let trendEnd = min(win.end, cal.date(byAdding: .day, value: 1, to: latestSelectableDay) ?? win.end)
        let dayCount = max(1, cal.dateComponents([.day], from: trendStart, to: trendEnd).day ?? 1)
        let endingAt = cal.date(byAdding: .day, value: -1, to: trendEnd) ?? trendEnd
        let container = DataStore.shared.container
        let gen = rhythmGeneration
        Task.detached {
            let bg = ModelContext(container)
            let weekday = StatsQueries.weekdayTotalsRange(context: bg, from: win.start, to: win.end)
            let grid = StatsQueries.punchcard(context: bg, from: win.start, to: win.end)
            // hourly 恰是 punch-card 的列和(同一批桶、同一 hour 分量)——直接派生,省掉第二次全窗口桶扫。
            let hourly = (0..<24).map { h in grid.reduce(0) { $0 + $1[h] } }
            let act = StatsQueries.activityTotalsRange(context: bg, from: win.start, to: win.end)
            let trend = StatsQueries.activityHistory(context: bg, days: dayCount, endingAt: endingAt)
                .map { DailyCount(day: $0.day, count: $0.active) }
            // Keys over time:day/week/month 按日;all 用按月(monthlyHistoryAll 在别处维护),这里置空。
            let daily: [DailyCount] = isAll ? [] : StatsQueries.dailyHistory(context: bg, days: dayCount, endingAt: endingAt)
            let ridge = StatsQueries.hourlyByDay(context: bg, days: 7, endingAt: endingAt)   // 近 7 天逐时脊线
            let section = RhythmSection(weekday: weekday, hourly: hourly, punchcard: grid,
                                        activeSeconds: act.activeSeconds, idleSeconds: act.idleSeconds,
                                        activeTrend: trend, dailyKeys: daily, ridge: ridge)
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard gen == self.rhythmGeneration else { return }   // 期间擦除了数据 → 丢弃在途结果
                let now = self.viewRange.window(anchor: self.selectedDate, calendar: statisticalCalendar)
                guard "\(now.start.timeIntervalSince1970)|\(now.end.timeIntervalSince1970)" == key else { return }   // 期间又切了 → 丢弃
                self.applyRhythmSection(section)
                self.rhythmWindowKey = key
                if !isCurrent {
                    if self.rhythmSectionCache[key] == nil { self.rhythmSectionCacheOrder.append(key) }
                    self.rhythmSectionCache[key] = section
                    while self.rhythmSectionCacheOrder.count > Self.derivedCacheLimit {
                        self.rhythmSectionCache.removeValue(forKey: self.rhythmSectionCacheOrder.removeFirst())
                    }
                }
            }
        }
    }

    /// 跨过自然日(午夜)的处理:如果用户当时正停在「今天」,自动滚到新的今天并刷新;
    /// 否则只刷新(7d/30d/streak 等「截至今天」的派生值会变)。新的一天 live 峰值清零。
    /// 由 60 秒计时器 + 每次 5s FlushBatch 调用 —— 检测只是比一下日期起点,极廉价。
    func checkDayRollover() {
        guard timeReady else { return }
        let currentToday = statisticalToday
        guard currentToday != lastKnownToday || currentTimeAssignment?.dayID != lastKnownDayID else { return }
        lastKnownDayID = currentTimeAssignment?.dayID
        let wasOnToday = selectedDate == lastKnownToday
        lastKnownToday = currentToday
        fingerprintComputedAt = nil
        fingerprintCache.removeAll()   // today-containing windows are now stale
        fingerprintCacheOrder.removeAll()
        rhythmSectionCache.removeAll()
        rhythmSectionCacheOrder.removeAll()
        // 含今天的窗口跨日后语义变了(昨天从「今天段」变「历史段」),两套窗口缓存一并作废。
        mouseWindowCache.removeAll()
        mouseWindowCacheOrder.removeAll()
        deviceWindowCache.removeAll()
        deviceWindowCacheOrder.removeAll()
        deviceWindowComputedAt = nil
        deviceWindowKey = ""
        todayLivePeak = 0
        todayFlushedTotal = 0
        todayDBPeak = 0
        todayPriorMaxTotal7 = 0
        todayPriorMaxPeak7 = 0
        liveUnflushed = 0
        menuToday = MenuToday()
        monitor.aggregator.resetDevicePeaks()   // 每设备峰值同步午夜清零,不跨天泄进新一天
        if wasOnToday {
            // 跳到新今天,后台快照会带回新基线;落地前 evaluateConfetti 因 baselinesForDay
            // ≠ 新今天而不评估(基线随快照原子落地,不再需要主线程同步补算)。
            applySelectedDate(currentToday)
        } else {
            refreshSnapshots()
        }
    }

    /// Recompute the Fingerprint page stats off-main over the current viewRange/selectedDate window,
    /// only if the window changed (or the cache is empty). Safe to call on every page appearance.
    /// Recompute the windowed fingerprint. Runs CONCURRENTLY with the main snapshot (own ModelContext on a
    /// detached task — NOT the shared SnapshotActor, which would serialize it behind the heavy day snapshot),
    /// and caches per window key so switching Day/Week/Month/All (or paging dates) hits cache instantly.
    /// Records 页：全历史扩展成就（与 selectedDate 无关，进页时算一次）。十来条全表扫描 +
    /// dayContext 循环同步跑主线程会卡进页 —— 模式同 refreshHistorySection:主线程先捕获要从
    /// self 读的输入(记录日/streak),detached 自建 ModelContext 全算(@Model 不跨 actor),
    /// 回主线程套用;recordsGeneration 守卫擦除期间的在途结果。
    func refreshRecords() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            self.refreshRecordsNow()
        }
    }

    private func refreshRecordsNow() {
        // 记录日从主线程捕获；当前 streak 在后台按今天重新查询。
        let recordDays = [peakKPMRecord?.day, peakDay?.day, bestDeleteRateRecord?.day].compactMap { $0 }
        let now = Date.now
        let gen = recordsGeneration
        let identitySnapshot = keyboardIdentitySnapshot
        let container = DataStore.shared.container
        Task.detached {
            let context = ModelContext(container)
            let kbs = (try? context.fetch(FetchDescriptor<KeyboardRecord>())) ?? []
            let activeResult = TimeQueryContext.currentDay(context).flatMap { try? StatisticalDayQueries.activity(context: context, currentDayID: $0.dayID) }
            let streak = activeResult?.confirmedStreak ?? StatsQueries.currentActiveStreak(context: context, now: now)
            let totalActiveDays = StatsQueries.totalActiveDays(context: context)
            let peakClickDay = StatsQueries.peakClickDay(context: context)
            let peakScrollDay = StatsQueries.peakScrollDay(context: context)
            let act = StatsQueries.activitySummary(context: context)
            let topKeyboards = StatsQueries.topKeyboards(
                context: context, keyboards: kbs, limit: 10,
                identitySnapshot: identitySnapshot
            )
            let topApps = StatsQueries.topApps(context: context)
            let periodRecords = StatsQueries.periodRecords(context: context)
            let screenTotals = StatsQueries.screenClickTotals(context: context)
            var ctxs: [Date: DayContext] = [:]
            for d in (recordDays + [act.peakActive?.day].compactMap({ $0 })) where ctxs[d] == nil {
                ctxs[d] = StatsQueries.dayContext(
                    context: context, day: d, keyboards: kbs,
                    identitySnapshot: identitySnapshot
                )
            }
            let dayContexts = ctxs   // 并发闭包不能捕 var,定型成 let 再过界
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard gen == self.recordsGeneration else { return }   // 期间擦除了数据 → 丢弃在途结果
                self.activeStreak = streak
                self.totalActiveDays = totalActiveDays
                self.peakClickDay = peakClickDay
                self.peakScrollDay = peakScrollDay
                self.peakActiveDay = act.peakActive
                self.peakIdleDay = act.peakIdle
                self.lifetimeActiveTime = TimeInterval(act.lifetimeActive)
                self.lifetimeIdleTime = TimeInterval(act.lifetimeIdle)
                self.topKeyboards = topKeyboards
                self.topApps = topApps
                self.periodRecords = periodRecords
                // DisplayNameStore 是 UI 层的 UserDefaults 读取,名字映射统一留在主线程做
                // (后台只带 raw (key, clicks) 过界)。先刷一次当前语言的屏名——内建屏的
                // localizedName 随 app 语言变,不刷会读到上次语言缓存的名字(切语言后显示旧语言)。
                DisplayNameStore.record(DisplayInfo.activeScreens())
                self.topScreens = screenTotals.map {
                    TopScreenRecord(name: DisplayNameStore.name(for: $0.key) ?? DisplayNameStore.vendorName(fromKey: $0.key) ?? String(localized: "Display"), clicks: $0.clicks)
                }
                self.recordDayContexts = dayContexts
                self.streakStartDay = activeResult?.confirmedStart ?? (streak > 0
                    ? self.statisticalCalendar.date(byAdding: .day, value: -(streak - 1), to: self.statisticalToday) : nil)
                self.streakIncomplete = activeResult.map { $0.hasUnknownPredecessor || $0.hasCoverageGap } ?? false
            }
        }
    }

    func refreshFingerprint() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            self.refreshFingerprintNow()
        }
    }

    private func refreshFingerprintNow() {
        let today = statisticalToday
        let win = viewRange.window(anchor: selectedDate, calendar: statisticalCalendar)
        let key = "\(win.start.timeIntervalSince1970)|\(win.end.timeIntervalSince1970)"
        // 含今天的窗口 = live,不吃/不存缓存(否则当天首算后整天冻结)——与 refreshHistorySection 同口径。
        let isCurrent = win.start <= today && today < win.end
        if !isCurrent {
            if let cached = fingerprintCache[key] {             // 历史窗口命中 → 秒切
                fingerprint = cached
                fingerprintWindowKey = key
                return
            }
            if key == fingerprintWindowKey && fingerprint.lifetimeKeystrokes > 0 { return }
        } else if key == fingerprintWindowKey, fingerprint.lifetimeKeystrokes > 0,
                  let last = fingerprintComputedAt, Date.now.timeIntervalSince(last) < 10 {
            // 当前(含今天)窗口不缓存,但**节流**:同窗口已有数据且 <10s 内算过 → 跳过,
            // 避免每次进页(Fingerprint / Dashboard .task)都重扫 KeystrokeBucket(全库最大表)。
            return
        }
        guard key != fingerprintInFlightKey else { return }     // 同窗口已在算 → 不重复全表扫
        fingerprintInFlightKey = key
        let container = DataStore.shared.container
        let excludeShiftOnly = combosExcludeShiftOnly
        let gen = fingerprintGeneration
        Task.detached {
            let bg = ModelContext(container)
            let stats = StatsQueries.fingerprintStats(context: bg, from: win.start, to: win.end,
                                                      excludeShiftOnly: excludeShiftOnly)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.fingerprintInFlightKey == key { self.fingerprintInFlightKey = "" }
                // discard if the window changed while we were computing (rapid switching),
                // or the generation moved (erase-all / caliber change mid-flight)
                guard gen == self.fingerprintGeneration else { return }
                let now = self.viewRange.window(anchor: self.selectedDate, calendar: statisticalCalendar)
                guard "\(now.start.timeIntervalSince1970)|\(now.end.timeIntervalSince1970)" == key else { return }
                self.fingerprint = stats
                self.fingerprintWindowKey = key
                self.fingerprintComputedAt = .now
                if !isCurrent {
                    if self.fingerprintCache[key] == nil { self.fingerprintCacheOrder.append(key) }
                    self.fingerprintCache[key] = stats
                    while self.fingerprintCacheOrder.count > Self.derivedCacheLimit {
                        self.fingerprintCache.removeValue(forKey: self.fingerprintCacheOrder.removeFirst())
                    }
                }
            }
        }
    }

    /// 把 EventAggregator 的 5 秒批次直接增量套到 UI 快照。这里只做 O(batch) 的纯内存加法；
    /// SwiftData 写入由 RuntimeStoreWriter 在后台完成，60 秒全量快照负责周期校准。
    func applyRuntimeFlush(_ batch: EventAggregator.FlushBatch) {
        checkDayRollover()
        let cal = statisticalCalendar
        let today = statisticalToday
        let belongsToToday = batch.assignment.map { $0.dayID == currentTimeAssignment?.dayID }
        let todayBuckets = batch.buckets.filter { belongsToToday ?? (cal.startOfDay(for: $0.bucketStart) == today) }
        let todayKeys = batch.keyDeltas.filter { $0.day == today }
        let todayCombos = batch.combos.filter { $0.day == today }
        let delta = Self.totals(from: todayBuckets)
        let forwardDelta = todayKeys.reduce(0) { total, key in
            total + ((key.usagePage == 0x07 && key.usage == 0x4C) ? key.delta : 0)
        }

        let previousLifetime = lifetimeTotal
        lifetimeTotal += batch.keyboardTotal
        for bucket in batch.buckets {
            rawKeyboardLifetimeTotals[bucket.deviceKey, default: 0] += bucket.total
        }
        todayFlushedTotal += delta.total
        if batch.peakDay == today {
            todayDBPeak = max(todayDBPeak, batch.dailyPeak)
        }

        // 菜单栏弹窗始终显示今天；同一批只赋值一次，避免多个字段连续触发 View 重算。
        var menu = menuToday
        let previousMenuDeletes = Int((menu.deleteRate * Double(max(menu.total, 1))).rounded())
        menu.total += delta.total
        let batchDeletes = delta.backspaces + (deleteRateMode == .allDeletes ? forwardDelta : 0)
        let menuDeletes = previousMenuDeletes + batchDeletes
        menu.deleteRate = menu.total > 0 ? Double(menuDeletes) / Double(menu.total) : 0
        menu.peakKPM = max(menu.peakKPM, todayLivePeak, batch.peakDay == today ? batch.dailyPeak : 0)
        menu.breakdown = Self.addBreakdown(
            menu.breakdown,
            buckets: todayBuckets,
            devices: devices,
            identitySnapshot: keyboardIdentitySnapshot
        )
        menu.keyHeatmap = Self.addKeyCounts(menu.keyHeatmap, deltas: todayKeys)
        menu.combosTop = Self.addCombos(menu.combosTop, deltas: todayCombos,
                                       limit: 25, excludeShiftOnly: combosExcludeShiftOnly)

        let todayMouse = batch.mouse.filter { belongsToToday ?? (cal.startOfDay(for: $0.bucketStart) == today) }
        for m in todayMouse {
            menu.leftClicks += m.leftClicks
            menu.rightClicks += m.rightClicks
            menu.middleClicks += m.middleClicks
        }
        let todayApps = batch.appKeys.filter { belongsToToday ?? (cal.startOfDay(for: $0.bucketStart) == today) }
        menu.appsToday = Self.addAppShares(menu.appsToday, deltas: todayApps)
        menuToday = menu

        // 主窗口正在看历史日时，today mirror 仍更新，但历史快照保持冻结。
        guard isViewingToday else {
            evaluateMilestones(previousLifetime: previousLifetime)
            return
        }
        // 主窗 orderOut / 最小化后只维护 HUD、菜单栏与里程碑所需的 today mirrors；
        // 大量图表数组留到重开窗口时跨 writer barrier 全量校准，避免后台无消费者更新。
        guard isMainContentVisible else {
            evaluateMilestones(previousLifetime: previousLifetime)
            evaluateConfetti()
            return
        }

        dailyTotals = Self.addTotals(dailyTotals, delta)
        forwardDeletes += forwardDelta
        breakdown = Self.addBreakdown(
            breakdown,
            buckets: todayBuckets,
            devices: devices,
            identitySnapshot: keyboardIdentitySnapshot
        )
        hourlyTotals = Self.addHourly(hourlyTotals, buckets: todayBuckets, calendar: batch.assignment?.context.calendar ?? Calendar.current)
        keyHeatmap = Self.addKeyCounts(keyHeatmap, deltas: todayKeys)
        combosTop = Self.addCombos(combosTop, deltas: todayCombos,
                                  limit: max(combosLimit, 25), excludeShiftOnly: combosExcludeShiftOnly)
        sevenDayTotal += delta.total
        thirtyDayTotal += delta.total
        dailyHistory7 = Self.addDailyCount(dailyHistory7, day: today, delta: delta.total)
        weeklyAverage = sevenDayTotal / max(1, dailyHistory7.count)
        dailyHistory30 = Self.addDailyCount(dailyHistory30, day: today, delta: delta.total)
        yearHeatmap = Self.addDailyCount(yearHeatmap, day: today, delta: delta.total)

        let window = currentWindow
        let includesToday = window.start <= today && today < window.end
        if includesToday, mainSelection == "mouse" {
            for m in todayMouse {
                mouseLeftClicksToday += m.leftClicks
                mouseRightClicksToday += m.rightClicks
                mouseMiddleClicksToday += m.middleClicks
                mouseScrollsToday += m.scrollLines
            }
            let clickDeltas = batch.clickCells.filter { $0.day == today }.map {
                ClickCell(displayKey: $0.displayKey, gridX: $0.gridX, gridY: $0.gridY, count: $0.delta)
            }
            if !clickDeltas.isEmpty { mouseClickHeatmap.add(clickDeltas) }
            let clickDelta = todayMouse.reduce(0) { $0 + $1.leftClicks + $1.rightClicks + $1.middleClicks }
            let scrollDelta = todayMouse.reduce(0) { $0 + $1.scrollLines }
            mouseDailyHistory30 = Self.addDailyCount(mouseDailyHistory30, day: today, delta: clickDelta)
            mouseScrollHistory30 = Self.addDailyCount(mouseScrollHistory30, day: today, delta: scrollDelta)
        }
        if includesToday, mainSelection == "apps" {
            appsToday = Self.addAppShares(appsToday, deltas: todayApps)
        }

        evaluateMilestones(previousLifetime: previousLifetime)
        evaluateConfetti()
    }

    nonisolated private static func totals(from buckets: [EventAggregator.BucketSnapshot]) -> DailyTotals {
        var out = DailyTotals()
        for b in buckets {
            out.total += b.total; out.backspaces += b.backspaces; out.modifiers += b.modifiers
            out.letters += b.letters; out.digits += b.digits; out.space += b.space; out.other += b.other
        }
        return out
    }

    nonisolated private static func addTotals(_ lhs: DailyTotals, _ rhs: DailyTotals) -> DailyTotals {
        DailyTotals(total: lhs.total + rhs.total,
                    backspaces: lhs.backspaces + rhs.backspaces,
                    modifiers: lhs.modifiers + rhs.modifiers,
                    letters: lhs.letters + rhs.letters,
                    digits: lhs.digits + rhs.digits,
                    space: lhs.space + rhs.space,
                    other: lhs.other + rhs.other)
    }

    nonisolated static func addBreakdown(
        _ current: [KeyboardBreakdown],
        buckets: [EventAggregator.BucketSnapshot],
        devices: [HIDDeviceInfo],
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [KeyboardBreakdown] {
        guard !buckets.isEmpty else { return current }
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let info = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        let resolver = KeyboardIdentityResolver(snapshot: identitySnapshot)
        for b in buckets {
            let canonicalID = resolver.canonicalID(for: b.deviceKey)
            if var row = byID[canonicalID] {
                row.keystrokes += b.total
                byID[canonicalID] = row
            } else {
                let resolvedTransport = resolver.transport(forCanonicalID: canonicalID)
                let resolvedName = resolver.displayName(for: canonicalID)
                byID[canonicalID] = KeyboardBreakdown(
                    id: canonicalID,
                    displayName: resolvedName == canonicalID
                        ? (info[b.deviceKey]?.displayName ?? b.deviceKey)
                        : resolvedName,
                    transport: resolvedTransport.isEmpty
                        ? (info[b.deviceKey]?.transport ?? "unknown")
                        : resolvedTransport,
                    keystrokes: b.total,
                    share: 0
                )
            }
        }
        let grand = byID.values.reduce(0) { $0 + $1.keystrokes }
        return byID.values.map { row in
            var copy = row
            copy.share = grand > 0 ? Double(copy.keystrokes) / Double(grand) : 0
            return copy
        }.sorted { $0.keystrokes > $1.keystrokes }
    }

    nonisolated private static func addHourly(
        _ current: [Int],
        buckets: [EventAggregator.BucketSnapshot],
        calendar: Calendar = .current
    ) -> [Int] {
        var out = current.count == 24 ? current : Array(repeating: 0, count: 24)
        let cal = calendar
        for b in buckets {
            let hour = cal.component(.hour, from: b.bucketStart)
            if out.indices.contains(hour) { out[hour] += b.total }
        }
        return out
    }

    nonisolated private static func addKeyCounts(
        _ current: [KeyCount],
        deltas: [EventAggregator.KeyDelta]
    ) -> [KeyCount] {
        guard !deltas.isEmpty else { return current }
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for d in deltas {
            let id = (UInt64(d.usagePage) << 32) | UInt64(d.usage)
            let count = (byID[id]?.count ?? 0) + d.delta
            byID[id] = KeyCount(usagePage: d.usagePage, usage: d.usage, count: count)
        }
        return Array(byID.values)
    }

    nonisolated private static func addCombos(
        _ current: [ComboTop],
        deltas: [EventAggregator.ComboSnapshot],
        limit: Int,
        excludeShiftOnly: Bool
    ) -> [ComboTop] {
        guard !deltas.isEmpty else { return current }
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for d in deltas where !(excludeShiftOnly && d.modifiers == "⇧") {
            let id = d.modifiers + "|" + d.baseKey
            var row = byID[id] ?? ComboTop(id: id, modifiers: d.modifiers, baseKey: d.baseKey, count: 0)
            row.count += d.count
            byID[id] = row
        }
        return Array(byID.values).sorted { $0.count > $1.count }.prefix(limit).map { $0 }
    }

    nonisolated private static func addAppShares(
        _ current: [AppShare],
        deltas: [EventAggregator.AppKeystrokeSnapshot]
    ) -> [AppShare] {
        guard !deltas.isEmpty else { return current }
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for d in deltas {
            var row = byID[d.bundleID] ?? AppShare(
                id: d.bundleID, displayName: d.displayName,
                keystrokes: 0, leftClicks: 0, foregroundSeconds: 0
            )
            if !d.displayName.isEmpty { row.displayName = d.displayName }
            row.keystrokes += d.keystrokes
            row.leftClicks += d.leftClicks
            byID[d.bundleID] = row
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.keystrokes != rhs.keystrokes { return lhs.keystrokes > rhs.keystrokes }
            if lhs.foregroundSeconds != rhs.foregroundSeconds { return lhs.foregroundSeconds > rhs.foregroundSeconds }
            return lhs.displayName < rhs.displayName
        }
    }

    nonisolated private static func addDailyCount(
        _ current: [DailyCount],
        day: Date,
        delta: Int
    ) -> [DailyCount] {
        guard delta != 0 else { return current }
        var out = current
        if let index = out.firstIndex(where: { $0.day == day }) {
            out[index] = DailyCount(day: day, count: out[index].count + delta)
        } else {
            out.append(DailyCount(day: day, count: delta))
            out.sort { $0.day < $1.day }
        }
        return out
    }

    /// 启动首刷 —— **不再同步全算阻塞首帧**(那是 Intel 核显上「开窗图表卡卡的」根因:主线程被一堆
    /// 同步 DB 查询占住,首帧出不来、入场动画也拿不到帧)。改为:① 当日/窗口快照走既有后台
    /// `SnapshotActor`(与切日期同一条路,off-main 算完回主线程套用);② lifetime/月历等 date-invariant
    /// 重查询(全表扫描)另起 detached task。主线程立即可绘制窗口、空态秒出,数据随后填入。
    /// milestone/confetti **不在此评估**(避免启动误放;它们随后续增量 / 60s 刷新跑)。只在 `init` 用。
    func bootstrapSnapshots() {
        guard timeReady else { return }
        let container = DataStore.shared.container
        // date-invariant 重查询(lifetime 全表扫描 + 12/全部月历)→ 后台算,回主线程赋值。
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            let stats = await Task.detached(priority: .userInitiated) {
                Self.fetchInvariants(context: ModelContext(container))
            }.value
            // max(): lifetimeTotal 单调只升。本后台查询与 5s 增量更新无序——若增量
            // 先落了更新的值,别让这里的旧值把它压回去(否则计数会闪一下倒退)。
            self.lifetimeTotal = max(self.lifetimeTotal, stats.lifetimeTotal)
            self.activeStreak = stats.activeStreak
            self.lifetimeLetters = stats.lifetimeLetters
            self.lifetimeScroll = stats.lifetimeScroll
            self.lifetimeClicks = stats.lifetimeClicks
            self.lifetimeFirstDay = stats.lifetimeFirstDay
            self.monthlyHistory12 = stats.monthly12
            self.monthlyHistoryAll = stats.monthlyAll
            for (deviceKey, total) in stats.rawKeyboardLifetimeTotals {
                self.rawKeyboardLifetimeTotals[deviceKey] = max(
                    self.rawKeyboardLifetimeTotals[deviceKey] ?? 0,
                    total
                )
            }
            // 一次性「首见即静默标记」里程碑:在设好 lifetimeTotal 的**同一主线程块**里做(原子),
            // 保证不出现「lifetimeTotal 已是大数但 milestonesHit 仍空」的窗口——否则首个 evaluateMilestones
            // (增量/60s 刷新)读到大 lifetimeTotal、previousLifetime!=0,会跳过静默分支,在「重装保留数据/
            // 清过偏好」的机器上启动误放里程碑通知+彩带。previousLifetime=0 走 evaluateMilestones 的静默
            // seed 分支;已 seed 过(常规启动)则 crossed 为空、不放。
            self.evaluateMilestones(previousLifetime: 0)
        }
        // 当日/窗口快照(date-dependent 全字段)→ 后台 @ModelActor 算,回主线程套用。
        let params = SnapshotParams(
            date: selectedDate, isToday: isViewingToday,
            todayLivePeak: isViewingToday ? todayLivePeak : 0,
            viewRange: viewRange, combosLimit: combosLimit,
            combosExcludeShiftOnly: combosExcludeShiftOnly, now: .now,
            deleteRateMode: deleteRateMode,
            keyboardIdentitySnapshot: keyboardIdentitySnapshot
        )
        // 期间若切了日期/range(snapshotGeneration 变,或 selectedDate 不再等于 bootDate),丢弃这份陈旧的
        // 「今天」快照,别盖掉用户已导航到的那天(与 applySelectedDate 同一套世代守卫)。
        let gen = snapshotGeneration
        let bootDate = params.date
        Task { @MainActor [weak self] in
            guard let self else { return }
            let writeGen = self.runtimeWriteGeneration
            let pending = self.pendingRuntimeWrite
            await pending?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            guard gen == self.snapshotGeneration, self.selectedDate == bootDate else { return }
            if params.isToday, writeGen != self.runtimeWriteGeneration {
                self.rebuildDaySnapshot()
                return
            }
            let snap = await self.snapshotActor.build(params)
            guard gen == self.snapshotGeneration, self.selectedDate == bootDate else { return }
            if params.isToday, writeGen != self.runtimeWriteGeneration {
                self.rebuildDaySnapshot()
                return
            }
            self.applyDaySnapshot(snap)
            self.enqueueRuntimeWrite { writer in
                _ = await writer.setDailyPeakKPM(day: bootDate, peakKPM: snap.peakKPM)
            }
        }
    }

    /// `invariants`:是否重算与 selectedDate 无关的重查询(lifetime 全表扫描、month-to-date、
    /// 里程碑)。切日期时传 false —— 这些值不随日期变,跳过能明显减负。
    /// 全量刷新(60s 定时器 / 午夜滚动 / 擦除后)。date-dependent 全字段(含七日基线 / Records /
    /// 窗口设备统计 / 年历)走后台 `SnapshotActor`——与切日期**同一条实现**;旧的主线程同步副本
    /// 已删(曾经两份逐字对齐、注释要求"改一边同步另一边",是长期维护债 + .all 档主线程冻结源)。
    /// `invariants` 再带上 lifetime/月历 + 里程碑(同样后台算,回主线程套用)。
    func refreshSnapshots(invariants: Bool = true) {
        guard timeReady else { return }
        rebuildDaySnapshot()
        // Rhythm / Keyboards 页可见时 60s 保鲜含今天的窗口(历史窗口有缓存,不重算;其余页没人读
        // 这些字段)。Mouse 页由 flush 回调驱动(数据只随鼠标活动变),不吃 60s 定时器。
        if mainSelection == "rhythm" { refreshHistorySection() }
        if mainSelection == "sources" { refreshDeviceWindow() }
        if invariants { refreshInvariants() }
    }

    /// date-invariant 重查询的一次性抓取(lifetime 总量 / 首日 / 月历)。bootstrap 与周期
    /// refreshInvariants 共用,别再长出第三份手抄。
    private struct InvariantStats: Sendable {
        let activeStreak: Int
        let lifetimeTotal: Int
        let lifetimeLetters: Int
        let lifetimeScroll: Int
        let lifetimeClicks: Int
        let lifetimeFirstDay: Date?
        let monthly12: [DailyCount]
        let monthlyAll: [DailyCount]
        let rawKeyboardLifetimeTotals: [String: Int]
    }

    nonisolated private static func fetchInvariants(context: ModelContext) -> InvariantStats {
        InvariantStats(
            activeStreak: StatsQueries.currentActiveStreak(context: context),
            lifetimeTotal: StatsQueries.lifetimeTotal(context: context),
            lifetimeLetters: StatsQueries.lifetimeLetters(context: context),
            lifetimeScroll: StatsQueries.lifetimeScrollLines(context: context),
            lifetimeClicks: StatsQueries.lifetimeClicks(context: context),
            lifetimeFirstDay: StatsQueries.lifetimeFirstDay(context: context),
            monthly12: StatsQueries.monthlyHistory12(context: context, endingAt: .now),
            monthlyAll: StatsQueries.monthlyHistoryAll(context: context, endingAt: .now),
            rawKeyboardLifetimeTotals: StatsQueries.rawDeviceLifetimeTotals(context: context)
        )
    }

    /// lifetime/月历 off-main 重算 + 里程碑评估。gen 守卫:期间擦除/切日 → 丢弃在途结果
    /// (擦除路径末尾的 refreshSnapshots 会再派一轮,拿到空库的 0;lifetime 字段擦除时已手动清零)。
    private func refreshInvariants() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            self.refreshInvariantsNow()
        }
    }

    private func refreshInvariantsNow() {
        let previousLifetime = lifetimeTotal
        let gen = snapshotGeneration
        let container = DataStore.shared.container
        Task.detached(priority: .utility) {
            let stats = Self.fetchInvariants(context: ModelContext(container))
            await MainActor.run { [weak self] in
                guard let self, gen == self.snapshotGeneration else { return }
                self.lifetimeTotal = max(self.lifetimeTotal, stats.lifetimeTotal)
                self.activeStreak = stats.activeStreak
                self.lifetimeLetters = stats.lifetimeLetters
                self.lifetimeScroll = stats.lifetimeScroll
                self.lifetimeClicks = stats.lifetimeClicks
                self.lifetimeFirstDay = stats.lifetimeFirstDay
                self.monthlyHistory12 = stats.monthly12
                self.monthlyHistoryAll = stats.monthlyAll
                for (deviceKey, total) in stats.rawKeyboardLifetimeTotals {
                    self.rawKeyboardLifetimeTotals[deviceKey] = max(
                        self.rawKeyboardLifetimeTotals[deviceKey] ?? 0,
                        total
                    )
                }
                self.evaluateMilestones(previousLifetime: previousLifetime)
            }
        }
    }

    /// 当前 tab 的取数窗口 = `viewRange` 在 selectedDate 上的自然周/月/天/全部。Mouse/Apps/
    /// Keyboards 的窗口字段读它;Dashboard 不读这些字段(它固定按天,见各自 day 字段)。
    private var currentWindow: (start: Date, end: Date) { viewRange.window(anchor: selectedDate, calendar: statisticalCalendar) }

    /// Apps 页窗口聚合。**off-main + 只在 Apps 页可见时跑**——appSharesRange 在 .all 档 ~27ms,
    /// 曾在主线程、且每次 app 击键 flush 都白算(哪页都触发)。切日期/60s 快照本就带 appsToday,
    /// 离开页面时 flush 不必重算。
    func refreshAppsSnapshot() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let writeGen = self.runtimeWriteGeneration
            let pending = self.pendingRuntimeWrite
            await pending?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            let window = self.currentWindow
            let today = statisticalToday
            let includesToday = window.start <= today && today < window.end
            guard !includesToday || writeGen == self.runtimeWriteGeneration else {
                self.refreshAppsSnapshot()
                return
            }
            self.refreshAppsSnapshotNow(writeGen: writeGen)
        }
    }

    private func refreshAppsSnapshotNow(writeGen: UInt64) {
        guard isMainContentVisible, mainSelection == "apps" else { return }
        let w = currentWindow
        let key = "\(w.start.timeIntervalSince1970)|\(w.end.timeIntervalSince1970)"
        let today = statisticalToday
        let includesToday = w.start <= today && today < w.end
        let gen = snapshotGeneration
        let container = DataStore.shared.container
        Task.detached(priority: .utility) {
            let shares = StatsQueries.appSharesRange(context: ModelContext(container),
                                                     from: w.start, to: w.end)
            await MainActor.run { [weak self] in
                guard let self, gen == self.snapshotGeneration else { return }
                let now = self.currentWindow
                guard "\(now.start.timeIntervalSince1970)|\(now.end.timeIntervalSince1970)" == key else { return }
                if includesToday, writeGen != self.runtimeWriteGeneration {
                    // 查询期间有新的 app 运行期写入；旧结果不能再盖回去。
                    self.refreshAppsSnapshot()
                    return
                }
                self.appsToday = shares
            }
        }
    }

    func refreshActivitySnapshot(context: ModelContext? = nil) {
        guard timeReady else { return }
        let ctx = context ?? ModelContext(DataStore.shared.container)
        let w = currentWindow
        let totals = StatsQueries.activityTotalsRange(context: ctx, from: w.start, to: w.end)
        activeTimeToday = totals.activeTime
        idleTimeToday = totals.idleTime
    }

    func scheduleMouseRefresh() {
        guard mainSelection == "mouse" else { return }   // 窗口鼠标字段只有 Mouse 页消费,别的页 flush 不白算
        guard !pendingMouseRefresh else { return }
        pendingMouseRefresh = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingMouseRefresh = false
            self.refreshMouseSnapshot()
        }
    }

    /// Mouse 页窗口聚合的「历史段」切片(窗口 ∩ 今天之前;数据已冻结,可按窗口缓存)。
    struct MouseWindowSlice: Sendable {
        let totals: StatsQueries.MouseTotals
        let heatmap: ClickHeatmap
    }

    func invalidateMouseWindowCache() {
        mouseWindowCache.removeAll()
        mouseWindowCacheOrder.removeAll()
        mouseRefreshInFlightKey = ""
        if mainSelection == "mouse" { refreshMouseSnapshot() }
    }

    /// Mouse 页窗口聚合(totals / 点击热力图 / 30 天趋势)。**全部 off-main**——.all 档的
    /// `mouseClickHeatmapRange` 全表扫 MouseClickCell(45 天库实测 ~1s)曾直接跑在主线程、
    /// 且由每次 mouse flush 触发(点「All」段控那一下本身就是一次点击):这就是切 All 后
    /// 光标反复转圈的元凶。历史段按窗口缓存,flush 重刷只算「今天」的单日增量再合并——
    /// 宽窗口只在首次进入时扫一次。守卫同 refreshHistorySection(snapshotGeneration + 窗口 key)。
    func refreshMouseSnapshot() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let writeGen = self.runtimeWriteGeneration
            let pending = self.pendingRuntimeWrite
            await pending?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            let includesToday = self.currentWindow.end > statisticalToday
            guard !includesToday || writeGen == self.runtimeWriteGeneration else {
                self.refreshMouseSnapshot()
                return
            }
            self.refreshMouseSnapshotNow(writeGen: writeGen)
        }
    }

    private func refreshMouseSnapshotNow(writeGen: UInt64) {
        guard isMainContentVisible, mainSelection == "mouse" else { return }
        let today = statisticalToday
        let w = currentWindow
        let key = "\(w.start.timeIntervalSince1970)|\(w.end.timeIntervalSince1970)"
        let histEnd = min(w.end, today)                    // 历史段上界(不含今天)
        let cachedHist = mouseWindowCache[key]
        let needHist = cachedHist == nil && w.start < histEnd
        if needHist {
            guard mouseRefreshInFlightKey != key else { return }   // 首扫在途,别叠加第二遍全表扫
            mouseRefreshInFlightKey = key
        }
        let includesToday = w.end > today
        let endingAt = selectedDate
        let gen = snapshotGeneration
        let container = DataStore.shared.container
        Task.detached(priority: .userInitiated) {   // 进页首扫走用户等待路径,别用 utility 被降级排队
            let bg = ModelContext(container)
            let hist: MouseWindowSlice
            if let cachedHist {
                hist = cachedHist
            } else if w.start < histEnd {
                hist = MouseWindowSlice(
                    totals: StatsQueries.mouseTotalsRange(context: bg, from: w.start, to: histEnd),
                    heatmap: ClickHeatmap(StatsQueries.mouseClickHeatmapRange(context: bg, from: w.start, to: histEnd)))
            } else {
                hist = MouseWindowSlice(totals: .init(), heatmap: ClickHeatmap())
            }
            var totals = hist.totals
            var heatmap = hist.heatmap
            if includesToday {
                // 今天段:totals 读今天的日汇总行(O(1)),热力图只扫今天的格子——恒便宜。
                let t = StatsQueries.mouseTotalsRange(context: bg, from: max(today, w.start), to: w.end)
                totals.leftClicks += t.leftClicks; totals.rightClicks += t.rightClicks
                totals.middleClicks += t.middleClicks; totals.scrolls += t.scrolls
                heatmap.add(StatsQueries.mouseClickHeatmapRange(context: bg, from: max(today, w.start), to: w.end))
            }
            let daily30 = StatsQueries.mouseDailyHistory(context: bg, days: 30, endingAt: endingAt)
            let scroll30 = StatsQueries.mouseScrollHistory(context: bg, days: 30, endingAt: endingAt)
            let histToCache = needHist ? hist : nil
            let mergedTotals = totals, mergedHeatmap = heatmap   // 并发闭包不能捕 var,定型成 let 再过界
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.mouseRefreshInFlightKey == key { self.mouseRefreshInFlightKey = "" }
                guard gen == self.snapshotGeneration else { return }   // 期间切日期/擦除 → 丢弃
                let now = self.currentWindow
                guard "\(now.start.timeIntervalSince1970)|\(now.end.timeIntervalSince1970)" == key else { return }
                if let histToCache {
                    if self.mouseWindowCache[key] == nil { self.mouseWindowCacheOrder.append(key) }
                    self.mouseWindowCache[key] = histToCache
                    while self.mouseWindowCacheOrder.count > Self.derivedCacheLimit {
                        self.mouseWindowCache.removeValue(forKey: self.mouseWindowCacheOrder.removeFirst())
                    }
                }
                if includesToday, writeGen != self.runtimeWriteGeneration {
                    // 保留已算好的冻结历史段；今天部分在查询期间变化，跨最新 writer barrier
                    // 只重算便宜的单日切片，避免旧结果覆盖增量 UI。
                    self.refreshMouseSnapshot()
                    return
                }
                self.mouseLeftClicksToday = mergedTotals.leftClicks
                self.mouseRightClicksToday = mergedTotals.rightClicks
                self.mouseMiddleClicksToday = mergedTotals.middleClicks
                self.mouseScrollsToday = mergedTotals.scrolls
                self.mouseClickHeatmap = mergedHeatmap
                self.mouseDailyHistory30 = daily30
                self.mouseScrollHistory30 = scroll30
            }
        }
    }

    // MARK: - Keyboards 页窗口设备统计(惰性,模式同 refreshFingerprint)

    /// Keyboards 页的窗口聚合(breakdown + 打字画像)。曾长在 DaySnapshot 里——.all 档
    /// `deviceTypingProfilesRange` 全表扫 KeystrokeBucket(45 天库实测 ~2s),消费方只有本页,
    /// 却让每次切日期/切 range/60s 刷新都白付,是「.all 加载久」的最大头。改为进页惰性:
    /// 历史窗口按 key 缓存秒回;含今天的窗口不缓存但 10s 节流。
    struct DeviceWindowStats: Sendable {
        let breakdown: [KeyboardBreakdown]
        let profiles: [String: DeviceTypingProfile]
    }

    func invalidateDeviceWindowCache() {
        deviceWindowCache.removeAll()
        deviceWindowCacheOrder.removeAll()
        deviceWindowKey = ""
        deviceWindowInFlightKey = ""
        deviceWindowComputedAt = nil
        deviceWindowGeneration &+= 1
        if mainSelection == "sources" { refreshDeviceWindow() }
    }

    func refreshDeviceWindow() {
        guard timeReady else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingRuntimeWrite?.value
            await self.pendingTimeObservation?.value
            try? await self.timeInbox?.drain()
            self.refreshDeviceWindowNow()
        }
    }

    private func refreshDeviceWindowNow() {
        let today = statisticalToday
        let w = currentWindow
        let key = "\(w.start.timeIntervalSince1970)|\(w.end.timeIntervalSince1970)"
        let isCurrent = w.start <= today && today < w.end
        if !isCurrent {
            if let cached = deviceWindowCache[key] {          // 历史窗口命中 → 秒切
                windowDeviceBreakdown = cached.breakdown
                windowDeviceProfiles = cached.profiles
                deviceWindowKey = key
                return
            }
            if key == deviceWindowKey && !windowDeviceProfiles.isEmpty { return }
        } else if key == deviceWindowKey, let last = deviceWindowComputedAt,
                  Date.now.timeIntervalSince(last) < 10 {
            return   // 含今天的窗口不缓存,但节流:进页/60s 刷不重扫全库桶表
        }
        guard deviceWindowInFlightKey != key else { return }
        deviceWindowInFlightKey = key
        let mode = deleteRateMode
        let gen = deviceWindowGeneration
        let identitySnapshot = keyboardIdentitySnapshot
        let container = DataStore.shared.container
        Task.detached(priority: .userInitiated) {   // 进页首扫走用户等待路径,别用 utility 被降级排队
            let bg = ModelContext(container)
            let keyboards = (try? bg.fetch(FetchDescriptor<KeyboardRecord>())) ?? []
            let stats = DeviceWindowStats(
                breakdown: StatsQueries.deviceBreakdownRange(
                    context: bg, from: w.start, to: w.end, keyboards: keyboards,
                    identitySnapshot: identitySnapshot
                ),
                profiles: StatsQueries.deviceTypingProfilesRange(
                    context: bg, from: w.start, to: w.end, deleteMode: mode,
                    identitySnapshot: identitySnapshot
                ))
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.deviceWindowInFlightKey == key { self.deviceWindowInFlightKey = "" }
                guard gen == self.deviceWindowGeneration else { return }   // 擦除/口径变 → 丢弃
                let now = self.currentWindow
                guard "\(now.start.timeIntervalSince1970)|\(now.end.timeIntervalSince1970)" == key else { return }
                self.windowDeviceBreakdown = stats.breakdown
                self.windowDeviceProfiles = stats.profiles
                self.deviceWindowKey = key
                self.deviceWindowComputedAt = .now
                if !isCurrent {
                    if self.deviceWindowCache[key] == nil { self.deviceWindowCacheOrder.append(key) }
                    self.deviceWindowCache[key] = stats
                    while self.deviceWindowCacheOrder.count > Self.derivedCacheLimit {
                        self.deviceWindowCache.removeValue(forKey: self.deviceWindowCacheOrder.removeFirst())
                    }
                }
            }
        }
    }

    private func fetchKeyHeatmap(context: ModelContext) -> [KeyCount] {
        Self.keyHeatmap(range: viewRange, date: selectedDate, context: context)
    }
}

/// 后台 ModelActor：拥有独立的 background `ModelContext`，在它上面算 `DaySnapshot`，把切日期的
/// 一批 SwiftData fetch 挪离主线程。**只读**；写仍走 `DataStore` 的 @MainActor writeContext。
actor SnapshotActor: ModelActor {
    nonisolated let modelContainer: ModelContainer
    nonisolated let modelExecutor: any ModelExecutor

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
        modelExecutor = BackgroundSerialModelExecutor(container: modelContainer)
    }
    fileprivate func build(_ params: AppState.SnapshotParams) -> AppState.DaySnapshot {
        AppState.buildDaySnapshot(context: modelContext, params: params)
    }
}
