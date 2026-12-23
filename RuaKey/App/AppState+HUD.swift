// HUD 显隐/confetti/里程碑/通知(从 AppState.swift 机械拆出,行为零变化;private→internal 的放宽仅为跨文件 extension 访问)。
import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftData
import UserNotifications

extension AppState {
    /// 今日总数 / Peak KPM 创「最近 7 日新高」时放一次全屏彩带。每个成就**每天仅一次**
    /// (UserDefaults 按日打点,跨重启不重复)。受 `milestonesEnabled` 控制,仅看今天时评估。
    /// 在 5s FlushBatch 增量路径里调。检测到就立刻放,**不论 RuaKey
    /// 前台后台**;放到哪块屏由 ConfettiController 负责(覆盖全部屏幕,见那里)。
    func evaluateConfetti() {
        guard milestonesEnabled, isViewingToday else { return }
        let today = statisticalToday
        // 基线必须属于「今天」:午夜后新快照落地前 priorMax* 还是昨天口径,不评估
        // (窗口极短——快照通常亚秒级落地;confetti 每成就每天一次,宁可迟到不可误放)。
        guard baselinesForDay == today else { return }
        if priorMaxTotal7 > 0, hudTodayTotal > priorMaxTotal7, !confettiFired("confettiTotalDay", today) {
            markConfetti("confettiTotalDay", today)
            fireConfetti()
        }
        if priorMaxPeak7 > 0, hudPeakKPM > priorMaxPeak7, !confettiFired("confettiPeakDay", today) {
            markConfetti("confettiPeakDay", today)
            fireConfetti()
        }
    }

    private func confettiFired(_ key: String, _ day: Date) -> Bool {
        let id = selectedDayID ?? currentTimeAssignment?.dayID
        if let id, UserDefaults.standard.string(forKey: key + "_dayID") == id.uuidString { return true }
        return UserDefaults.standard.double(forKey: key) == day.timeIntervalSinceReferenceDate
    }

    private func markConfetti(_ key: String, _ day: Date) {
        UserDefaults.standard.set(day.timeIntervalSinceReferenceDate, forKey: key)
        if let id = selectedDayID ?? currentTimeAssignment?.dayID {
            UserDefaults.standard.set(id.uuidString, forKey: key + "_dayID")
        }
    }

    func fireConfetti() {
        if confettiController == nil { confettiController = ConfettiController() }
        confettiController?.celebrate(origin: hudPosition)
    }

    func toggleHUD() { hudVisible.toggle() }

    /// 让 HUD 面板按当前内容尺寸重新测量并定位。Mini 用 compact(KPM) 不补零,数字位数
    /// 变化时窗口宽度需实时跟着收缩 —— 否则只在下次离散事件(切布局/重新浮现)才刷新。
    func repositionHUD() { hudController?.reposition() }

    func completeHUDStartup() {
        hudStartupGate.complete(startHUD: {
            applyHUDVisibility()
            hudController?.setShown(hudActive)
        }, startObservers: {
            syncHUDSystemObserver()
            syncTypingCompanionVisibility()
            configureBrief()
        })
    }

    /// Only the HUD and menu-bar readout need a key label. The companion resolves a transient cap position.
    var needsLiveKeyReadouts: Bool {
        hudVisible || (showMenuBarIcon && menuBarReadout == .lastKey)
    }

    var needsLiveKeyUpdates: Bool { needsLiveKeyReadouts || typingCompanionEnabled }

    func syncTypingCompanionVisibility() {
        guard hudStartupCompleted, !Self.isRunningTests, !Self.isBriefPreview else { return }
        guard typingCompanionEnabled else {
            typingCompanionController?.setShown(false)
            typingCompanionController = nil
            return
        }
        let shown = hudDesktopReady && !(typingCompanionHideInFullScreen && hudFullScreen)
        if shown, typingCompanionController == nil {
            typingCompanionController = TypingCompanionController(corner: typingCompanionCorner,
                                                                 layout: KBLayouts.layout(heatmapLayout),
                                                                 dodgeCursor: typingCompanionDodgeCursor,
                                                                 autoHideSeconds: typingCompanionAutoHideSeconds,
                                                                 hideInFullScreen: typingCompanionHideInFullScreen)
        }
        typingCompanionController?.setPointerTracking(isMonitoring)
        typingCompanionController?.setShown(shown)
    }

    func applyHUDVisibility() {
        syncLiveKeyUpdates()
        guard hudStartupCompleted, !Self.isRunningTests else { return }
        syncHUDSystemObserver()
        if hudVisible {
            if hudController == nil {
                hudController = HUDController(appState: self)
            }
            configureBrief()
            // 不立即显示 —— 等到有键盘输入(onLiveTick active)才 hudActive=true 自动浮现。
        } else {
            resetBrief()
            hudActive = false
            if hudController?.isPreviewingBrief != true {
                hudController?.close()
                hudController = nil
            }
        }
    }

    /// 无输入超过 hudAutoHideSeconds → 自动隐藏(0 = 不自动隐藏)。每秒由 onLiveTick 调。
    func evaluateHudAutoHide() {
        guard hudVisible, hudActive, hudAutoHideSeconds > 0, let last = lastInputAt else { return }
        if Date.now.timeIntervalSince(last) > Double(hudAutoHideSeconds) {
            hudActive = false
        }
    }

    func persistMilestonesHit() {
        if let data = try? JSONEncoder().encode(Array(milestonesHit).sorted()) {
            UserDefaults.standard.set(data, forKey: "milestonesHit")
        }
    }

    func evaluateMilestones(previousLifetime: Int) {
        guard milestonesEnabled else { return }
        let thresholds = Self.milestoneThresholds
        // First seen — record everything below current as "already hit" silently
        // so we never fire on startup when the user already has a lot of data.
        if milestonesHit.isEmpty && previousLifetime == 0 && lifetimeTotal > 0 {
            // Skip a noisy notification on first launch with pre-existing data:
            // mark all thresholds <= current as hit without firing.
            let already = thresholds.filter { $0 <= lifetimeTotal }
            milestonesHit = Set(already)
            return
        }
        let crossed = thresholds.filter { $0 <= lifetimeTotal && !milestonesHit.contains($0) }
        guard !crossed.isEmpty else { return }
        milestonesHit.formUnion(crossed)
        lastMilestone = crossed.sorted()
        fireMilestoneNotification(crossed: lastMilestone)
    }

    private func fireMilestoneNotification(crossed: [Int]) {
        let content = UNMutableNotificationContent()
        let formatted = crossed.map { $0.formatted(.number) }
        let listenedSince = lifetimeFirstDay.map { TimePresentation.date($0, calendar: statisticalCalendar) } ?? ""
        content.title = crossed.count == 1
            ? String(localized: "Milestone reached")
            : String(localized: "Milestones reached")
        let head = String(localized: "\(formatted.joined(separator: " · ")) keystrokes")
        if listenedSince.isEmpty {
            content.body = head
        } else {
            content.body = String(localized: "\(head), listening since \(listenedSince)")
        }
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: "milestone-\(crossed.map(String.init).joined(separator: "-"))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    func requestNotificationAuthorizationIfNeeded() {
        let key = "didRequestNotificationAuth"
        if UserDefaults.standard.bool(forKey: key) { return }
        UserDefaults.standard.set(true, forKey: key)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
