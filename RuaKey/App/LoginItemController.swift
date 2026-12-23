import Foundation
import ServiceManagement
import os.log

enum LoginItemController {
    private static let log = Logger(subsystem: "com.ryekee.RuaKey", category: "LoginItem")

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// 原始状态——`.requiresApproval`(被用户在系统设置 ▸ 登录项里禁了)对开关来说等于 off,
    /// 但 UI 要单独提示,不然开关静默弹回、用户不知道为什么。
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log.error("SMAppService toggle failed: \(error.localizedDescription)")
        }
    }
}
