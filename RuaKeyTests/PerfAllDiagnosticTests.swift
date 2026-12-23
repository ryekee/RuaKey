// 按需诊断:量化 .all 窗口各查询在**真实库副本**上的耗时(2026-07 「切 All 光标转圈」排查工具,
// 红线守卫主线程查询预算)。平时自动 skip;要跑:
//   dir=$(mktemp -d)
//   sqlite3 -readonly "$HOME/Library/Application Support/RuaKey/RuaKey.store" ".backup '$dir/input.store'"
//   sqlite3 "$dir/input.store" 'PRAGMA journal_mode=DELETE'
//   TEST_RUNNER_RUAKEY_PERF_DIAG=1 TEST_RUNNER_RUAKEY_PERF_STORE="$dir/input.store" \
//     xcodebuild -scheme RuaKey -destination 'platform=macOS' -parallel-testing-enabled NO \
//       -only-testing:RuaKeyTests/PerfAllDiagnosticTests test
import XCTest
import SwiftData
@testable import RuaKey

final class PerfAllDiagnosticTests: XCTestCase {
    private func ms(_ block: () -> Void) -> Double {
        let t0 = Date()
        block()
        return Date().timeIntervalSince(t0) * 1000
    }

    func testDashboardDaySnapshotTimings() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let day = try XCTUnwrap(TimeQueryContext.currentDay(ModelContext(container))?.label)
        let params = AppState.SnapshotParams(date: day, isToday: true, todayLivePeak: 0,
            viewRange: .day, combosLimit: 10, combosExcludeShiftOnly: true, now: day,
            deleteRateMode: .allDeletes, keyboardIdentitySnapshot: .empty)
        for _ in 0..<5 {
            let context = ModelContext(container)
            let start = ContinuousClock.now
            let snapshot = AppState.buildDaySnapshot(context: context, params: params)
            print("[dashboard-snapshot] \(start.duration(to: .now))")
            XCTAssertEqual(snapshot.sevenDayTotal, snapshot.dailyHistory7.map(\.count).reduce(0, +))
            XCTAssertEqual(snapshot.thirtyDayTotal, snapshot.dailyHistory30.map(\.count).reduce(0, +))
        }
    }

    func testScreenRankingTimings() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        for iteration in 0..<5 {
            func sample(_ model: Bool) -> [String: Int] {
                autoreleasepool {
                    let context = ModelContext(container)
                    let start = ContinuousClock.now
                    let rows = model ? StatsQueries.modelScreenClickTotals(context: context, limit: .max)
                                     : StatsQueries.screenClickTotals(context: context, limit: .max)
                    print("[screen-ranking] model=\(model) \(start.duration(to: .now))")
                    return Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.clicks) })
                }
            }
            let modelFirst = iteration.isMultiple(of: 2)
            XCTAssertEqual(sample(modelFirst), sample(!modelFirst))
        }
    }

    func testLiveHeatmapUpdateTimings() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let context = ModelContext(try TestDB.currentFileContainer(url: fixture.storeURL))
        let cells = StatsQueries.mouseClickHeatmapRange(context: context, from: .distantPast, to: .distantFuture)
        XCTAssertFalse(cells.isEmpty)
        guard !cells.isEmpty else { return }
        var reference = cells
        var indexed = ClickHeatmap(cells)
        var oldTimes: [Duration] = [], newTimes: [Duration] = []
        for batch in 0..<101 {
            let deltas = (0..<4).map { offset in
                var delta = cells[(batch * 7 + offset) % cells.count]
                delta.count = 1
                return delta
            }
            // The previous view can retain its snapshot during the update.
            let oldTime = ContinuousClock().measure {
                var byKey: [String: ClickCell] = [:]
                for cell in reference + deltas {
                    if let existing = byKey[cell.id] {
                        var updated = cell
                        updated.count += existing.count
                        byKey[cell.id] = updated
                    } else {
                        byKey[cell.id] = cell
                    }
                }
                reference = Array(byKey.values)
            }
            let previous = indexed
            let newTime = ContinuousClock().measure {
                withExtendedLifetime(previous) { indexed.add(deltas) }
            }
            oldTimes.append(oldTime)
            newTimes.append(newTime)
        }
        let result = indexed.screens.values.flatMap(\.cells)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0.count) }),
                       Dictionary(uniqueKeysWithValues: reference.map { ($0.id, $0.count) }))
        print("[heatmap-flush] cells=\(cells.count) before=\(oldTimes.sorted()[50]) after=\(newTimes.sorted()[50])")
    }

    func testAllWindowQueryTimings() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let ctx = ModelContext(try TestDB.currentFileContainer(url: fixture.storeURL))
        let from = Date.distantPast, to = Date.distantFuture
        var report: [(String, Double, Bool)] = []   // (名字, ms, 是否主线程路径)

        // —— 主线程路径(修复后仅剩 refreshActivitySnapshot;mouse/apps 已挪后台,见
        //     refreshMouseSnapshot / refreshAppsSnapshot 头注)——
        report.append(("activityTotalsRange(.all) [MAIN]",
                       ms { _ = StatsQueries.activityTotalsRange(context: ctx, from: from, to: to) }, true))

        // —— 后台路径(SnapshotActor / fingerprint / rhythm / mouse / apps)——
        report.append(("mouseClickHeatmapRange(.all) [BG]",
                       ms { _ = StatsQueries.mouseClickHeatmapRange(context: ctx, from: from, to: to) }, false))
        report.append(("mouseTotalsRange(.all) [BG]",
                       ms { _ = StatsQueries.mouseTotalsRange(context: ctx, from: from, to: to) }, false))
        report.append(("appSharesRange(.all) [BG]",
                       ms { _ = StatsQueries.appSharesRange(context: ctx, from: from, to: to) }, false))
        report.append(("mouseDailyHistory30 [BG]",
                       ms { _ = StatsQueries.mouseDailyHistory(context: ctx, days: 30) }, false))
        report.append(("deviceTypingProfilesRange(.all) [BG]",
                       ms { _ = StatsQueries.deviceTypingProfilesRange(
                           context: ctx, from: from, to: to,
                           deleteMode: .allDeletes, identitySnapshot: .empty
                       ) }, false))
        report.append(("keyHeatmapRange(.all) [BG]",
                       ms { _ = StatsQueries.keyHeatmapRange(context: ctx, from: from, to: to) }, false))
        report.append(("punchcard(.all) [BG]",
                       ms { _ = StatsQueries.punchcard(context: ctx, from: from, to: to) }, false))
        report.append(("fingerprintStats(.all) [BG]",
                       ms { _ = StatsQueries.fingerprintStats(context: ctx, from: from, to: to, excludeShiftOnly: true) }, false))

        for (name, t, _) in report {
            print(String(format: "[DEBUG-perf-all] %-42@ %8.1f ms", name as NSString, t))
        }
        // 红线:主线程路径任何一条 > 100ms 即为 beachball 元凶(点按段控后立刻有 mouse flush 触发)。
        for (name, t, isMain) in report where isMain {
            XCTAssertLessThan(t, 100, "[DEBUG-perf-all] 主线程查询超预算: \(name)")
        }
    }
}
