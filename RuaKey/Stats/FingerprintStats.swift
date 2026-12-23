import Foundation
import SQLite3
import SwiftData

/// Per-finger load (lifetime). Slots: 0..4 = L pinky,ring,middle,index,thumb; 5..9 = R thumb,index,middle,ring,pinky.
struct FingerLoad: Equatable, Sendable {
    var slots: [Int] = Array(repeating: 0, count: 10)
    var leftTotal: Int { slots[0...4].reduce(0, +) }
    var rightTotal: Int { slots[5...9].reduce(0, +) }
}

struct PowerUserStats: Equatable, Sendable {
    var comboTotal: Int = 0
    var keystrokeTotal: Int = 0
    var copy: Int = 0, paste: Int = 0, undo: Int = 0, save: Int = 0
    var topCombos: [ComboTop] = []
    var comboTrends: [String: [DailyCount]] = [:]   // combo id → 30-day daily series (top combos' sparklines)
    var shortcutSharePercent: Double { keystrokeTotal > 0 ? 100 * Double(comboTotal) / Double(keystrokeTotal) : 0 }
}

/// 「Typing DNA」六维画像(都归一到 0…1),给 Fingerprint 页 RKRadar hero。
/// 每维同时带一个固定「典型用户」基线 `ref`(无总体数据,用经验锚点,语义同原型的 mock ref)。
struct RadarProfile: Equatable, Sendable {
    var speed: Double = 0      // 峰值 KPM
    var stamina: Double = 0    // 活跃天日均击键量
    var accuracy: Double = 0   // 1 − 删除率
    var shortcut: Double = 0   // combo 占比
    var nightOwl: Double = 0   // 夜间(22:00–05:59)击键占比
    var burst: Double = 0      // 峰值速率 / 持续均速
    /// 固定「典型用户」基线(0…1),雷达上画灰虚线参照面。
    static let ref = RadarProfile(speed: 0.5, stamina: 0.5, accuracy: 0.7, shortcut: 0.4, nightOwl: 0.45, burst: 0.5)
}

/// Windowed typing identity. Recomputed off-main, cached in AppState; never on the hot path.
struct FingerprintStats: Equatable, Sendable {
    var letterPercent: [Double] = Array(repeating: 0, count: 27) // a-z then ';'
    var finger: FingerLoad = .init()
    var category: DailyTotals = .init()
    var power: PowerUserStats = .init()
    var profile: RadarProfile = .init()
    var lifetimeKeystrokes: Int = 0   // WINDOW total keystrokes; doubles as staleness / empty signal
}

extension StatsQueries {
    /// Windowed fingerprint stats over the half-open day range [from, to): per-key letter frequency
    /// (a-z + ';'), finger load, category mix, power-user combos. `lifetimeKeystrokes` holds the
    /// WINDOW total (kept as the field name for the staleness/empty signal). The per-combo sparkline
    /// trend is the EXCEPTION — it always uses a fixed recent 30-day window, NOT [from, to), so a
    /// narrow window doesn't flatten every sparkline.
    /// `excludeShiftOnly` 与 `combosTop` 同语义:过滤 `modifiers == "⇧"`(普通大写字母)——
    /// 否则大写多的用户 Combo master 榜被 ⇧+字母刷屏、SHORTCUT SHARE 虚高。
    static func fingerprintStats(context: ModelContext, from: Date, to: Date,
                                 excludeShiftOnly: Bool = false) -> FingerprintStats {
        var out = FingerprintStats()
        // Ledger bounds are date labels, not physical instants. Keep the All sentinel
        // and eastbound current label; clamping either to wall time drops valid history.
        let to = TimeQueryContext.hasLedger(context) ? to : Swift.min(to, Date.now)

        // 1) per-key counts (page 0x07) within [from, to): letters, ';', finger slots.
        // Finger load covers the full standard touch-typing key set (letters, digits, punctuation,
        // modifiers, edit keys) via FingerprintReference.fingerSlot, PLUS the two keys handled
        // explicitly below to avoid double-counting: space (0x2C, split 50/50 across thumbs) and
        // ⌘ (0xE3/0xE7 → L/R thumb). So finger.slots reflects real per-finger keypress load.
        let kp = (try? context.fetch(FetchDescriptor<KeyPressCount>(
            predicate: #Predicate { $0.usagePage == 0x07 && $0.day >= from && $0.day < to }))) ?? []
        var letters = Array(repeating: 0, count: 27)
        var space = 0
        for r in kp {
            let u = r.usage
            if u >= 0x04 && u <= 0x1D { letters[Int(u - 0x04)] += r.count }   // a-z
            else if u == 0x33 { letters[26] += r.count }                       // ';'
            if u == 0x2C { space += r.count }                                  // space → thumbs (split below)
            if let slot = FingerprintReference.fingerSlot[Int(u)] { out.finger.slots[slot] += r.count }
            if u == 0xE3 { out.finger.slots[4] += r.count }                    // left ⌘ → L thumb
            if u == 0xE7 { out.finger.slots[5] += r.count }                    // right ⌘ → R thumb
        }
        out.finger.slots[4] += space / 2                                       // space split 50/50
        out.finger.slots[5] += space - space / 2
        let lt = letters.reduce(0, +)
        if lt > 0 { out.letterPercent = letters.map { 100 * Double($0) / Double(lt) } }

        // 2) windowed category mix (sum DailySummary within [from, to))
        let ds = (try? context.fetch(FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.day >= from && $0.day < to }))) ?? []
        var total = 0, back = 0, mod = 0, letCount = 0, dig = 0, sp = 0, oth = 0
        var fwd = 0, maxPeakKPM = 0, activeDays = 0
        for d in ds {
            total += d.total; back += d.backspaces; mod += d.modifiers
            letCount += d.letters; dig += d.digits; sp += d.space; oth += d.other
            fwd += d.forwardDeletes
            maxPeakKPM = max(maxPeakKPM, d.peakKPM)

        }
        activeDays = Dictionary(grouping: ds, by: \.day).values.filter { $0.reduce(0) { $0 + $1.total } > 0 }.count
        out.category = DailyTotals(total: total, backspaces: back, modifiers: mod,
                                   letters: letCount, digits: dig, space: sp, other: oth)
        out.lifetimeKeystrokes = total

        // 3) power-user: windowed combos (grouping / counts / topCombos) over [from, to).
        let cal = TimeQueryContext.calendar(context)
        let combos = (try? context.fetch(FetchDescriptor<ModifierComboRecord>(
            predicate: #Predicate { $0.day >= from && $0.day < to }))) ?? []
        var grouped: [String: ComboTop] = [:]
        var comboTotal = 0
        for r in combos {
            if excludeShiftOnly && r.modifiers == "⇧" { continue }
            comboTotal += r.count
            let key = r.modifiers + "|" + r.baseKey
            var c = grouped[key] ?? ComboTop(id: key, modifiers: r.modifiers, baseKey: r.baseKey, count: 0)
            c.count += r.count
            grouped[key] = c
            if r.modifiers == "⌘" {
                switch r.baseKey {
                case "C": out.power.copy += r.count
                case "V": out.power.paste += r.count
                case "Z": out.power.undo += r.count
                case "S": out.power.save += r.count
                default: break
                }
            }
        }
        out.power.comboTotal = comboTotal
        out.power.keystrokeTotal = total
        out.power.topCombos = grouped.values.sorted { $0.count > $1.count }.prefix(12).map { $0 }

        // per-combo daily trend EXCEPTION: a fixed recent 30-day window, independent of [from, to),
        // so a narrow fingerprint window doesn't flatten every sparkline.
        let endDay = TimeQueryContext.currentDay(context)?.label ?? cal.startOfDay(for: .now)
        let trendLabels = TimeQueryContext.historyLabels(context, days: 30, endingAt: endDay)
        let trendStart = trendLabels.min() ?? endDay
        let trendCombos = (try? context.fetch(FetchDescriptor<ModifierComboRecord>(
            predicate: #Predicate { $0.day >= trendStart }))) ?? []
        var byComboDay: [String: [Date: Int]] = [:]
        for r in trendCombos {
            byComboDay[r.modifiers + "|" + r.baseKey, default: [:]][cal.startOfDay(for: r.day), default: 0] += r.count
        }
        // 30-day daily series for each top combo (fill 0 for missing days) — drives the row sparkline
        for c in out.power.topCombos {
            let dayMap = byComboDay[c.id] ?? [:]
            out.power.comboTrends[c.id] = trendLabels.map { DailyCount(day: $0, count: dayMap[$0] ?? 0) }
        }

        // 4) Typing DNA 雷达(6 维 → 0…1)。speed/accuracy/stamina/shortcut 取自上面已聚合的量;
        // night-owl / burst 扫同一窗口的桶(含历史小时桶),仅内存聚合,不落库。
        out.profile = Self.typingProfile(
            context: context, from: from, to: to,
            total: total, deletes: back + fwd, maxPeakKPM: maxPeakKPM,
            activeDays: activeDays, comboTotal: comboTotal
        )
        return out
    }

    /// 把窗口聚合量 + 分批桶扫描压成 6 维归一画像。各维 clamp 到 [0,1];空数据返回全 0。
    private static func typingProfile(context: ModelContext, from: Date, to: Date,
                                      total: Int, deletes: Int, maxPeakKPM: Int,
                                      activeDays: Int, comboTotal: Int) -> RadarProfile {
        guard total > 0 else { return RadarProfile() }
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }

        // SPEED:窗口最大 peak KPM(500≈极快)。
        let speed = clamp(Double(maxPeakKPM) / 500)
        // STAMINA:活跃天日均击键量(8000/天≈重度)。
        let avgDaily = activeDays > 0 ? Double(total) / Double(activeDays) : 0
        let stamina = clamp(avgDaily / 8000)
        // ACCURACY:删除率(⌫%)→ 0…1 的 S 形(Hill)映射。15% = 0.5(半准点),指数 2.7 控陡度 ——
        // 低删除率不「顶满」也不「衰减太凶」:0%=1、5%≈0.95、10%≈0.75、15%=0.5、20%≈0.25。
        let delRate = Double(deletes) / Double(total)
        let accuracy = clamp(1 / (1 + pow(delRate / 0.15, 2.7)))
        // SHORTCUT:combo 占比(12% = 高手)。
        let shortcut = clamp((Double(comboTotal) / Double(total)) / 0.12)

        let (nightKeys, bucketTotal, activeSlots) = profileBucketTotals(context: context, from: from, to: to)
        // NIGHT OWL:夜间击键占比(35% = 满)。
        let nightOwl = bucketTotal > 0 ? clamp((Double(nightKeys) / Double(bucketTotal)) / 0.35) : 0
        // BURST:峰值速率 / 持续均速。均速 = 总击键 /(原始活跃槽 × 5s)× 60。
        let avgKPM = activeSlots > 0 ? Double(bucketTotal) / (Double(activeSlots) * 5.0) * 60.0 : 0
        let burst = avgKPM > 0 ? clamp((Double(maxPeakKPM) / avgKPM - 1.5) / 2.5) : 0

        return RadarProfile(speed: speed, stamina: stamina, accuracy: accuracy,
                            shortcut: shortcut, nightOwl: nightOwl, burst: burst)
    }

    private typealias ProfileBucketTotals = (nightKeys: Int, bucketTotal: Int, activeSlots: Int)

    private static func profileBucketTotals(context: ModelContext, from: Date, to: Date) -> ProfileBucketTotals {
        let hasLedger = TimeQueryContext.hasLedger(context)
        if let totals = withReadOnlyStore(context: context, { db in
            savedProfileBucketTotals(db: db, from: from, to: to, hasLedger: hasLedger)
        }) { return totals }

        let calendars = TimeQueryContext.capturedCalendars(context)
        var nightKeys = 0, bucketTotal = 0, activeSlots = 0
        do {
            for descriptor in try TimeQueryContext.bucketDescriptors(context, from: from, to: to) {
                try context.enumerate(descriptor, batchSize: 2_000) { b in
                    guard b.total > 0 else { return }
                    bucketTotal += b.total; activeSlots += b.activeSlots
                    let calendar = b.contextID.flatMap { calendars[$0] } ?? Calendar.current
                    let hour = calendar.component(.hour, from: b.timestamp)
                    if hour >= 22 || hour < 6 { nightKeys += b.total }
                }
            }
        } catch { nightKeys = 0; bucketTotal = 0; activeSlots = 0 }
        return (nightKeys, bucketTotal, activeSlots)
    }

    /// Matches bucketDescriptors: a full ledger window includes even unassigned legacy rows.
    /// A narrower ledger window uses the statistical sequence; pre-ledger stores use instants.
    private static func savedProfileBucketTotals(db: OpaquePointer, from: Date, to: Date,
                                                 hasLedger: Bool) -> ProfileBucketTotals? {
        let fullLedger = hasLedger && from == .distantPast && to == .distantFuture
        var sql = """
        SELECT b.ZTOTAL, b.ZACTIVESLOTS, b.ZTIMESTAMP, c.Z_PK, c.ZIDENTIFIER
        FROM ZKEYSTROKEBUCKET b
        LEFT JOIN ZTIMECONTEXTRECORD c ON c.ZCONTEXTID = b.ZCONTEXTID
        WHERE b.ZTOTAL > 0
        """
        if !fullLedger {
            sql += hasLedger
                ? " AND b.ZDAYSEQUENCE IN (SELECT ZSEQUENCE FROM ZSTATISTICALDAYRECORD WHERE ZLABEL >= ?1 AND ZLABEL < ?2)"
                : " AND b.ZTIMESTAMP >= ?1 AND b.ZTIMESTAMP < ?2"
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        if !fullLedger {
            guard sqlite3_bind_double(stmt, 1, from.timeIntervalSinceReferenceDate) == SQLITE_OK,
                  sqlite3_bind_double(stmt, 2, to.timeIntervalSinceReferenceDate) == SQLITE_OK else { return nil }
        }

        var calendars = SavedBucketCalendars()
        var totals: ProfileBucketTotals = (0, 0, 0)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let keys = Int(sqlite3_column_int64(stmt, 0))
                totals.bucketTotal += keys
                totals.activeSlots += Int(sqlite3_column_int64(stmt, 1))
                let time = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 2))
                let calendar = calendars.calendar(statement: stmt, keyColumn: 3, identifierColumn: 4)
                let hour = calendar.component(.hour, from: time)
                if hour >= 22 || hour < 6 { totals.nightKeys += keys }
            case SQLITE_DONE:
                return totals
            default:
                return nil
            }
        }
    }
}
