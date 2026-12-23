import Sparkle
import SwiftUI

/// Sparkle 自动更新封装(单例)。`SPUStandardUpdaterController` 在 init 时启动 updater——
/// 按 Info.plist 的 `SUFeedURL`(GitHub Releases 的 appcast)+ `SUPublicEDKey`(EdDSA 公钥)
/// 做计划检查与验签下载。首次启动会弹一次「是否自动检查更新」(标准 Sparkle 行为)。
///
/// 隐私:这是 app 唯一的网络出口——只向 GitHub 查/下更新,**绝不发送任何按键数据**。
/// 用户可在设置里关掉自动检查。
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()

    private let controller: SPUStandardUpdaterController?

    private init() {
        guard !AppState.isBriefPreview, !AppState.isRunningTests else {
            controller = nil
            return
        }
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    /// 用户手动「检查更新」—— 弹标准 Sparkle UI(有更新→提示下载,无→提示已是最新)。
    func checkForUpdates() {
        controller?.updater.checkForUpdates()
    }

    /// 是否后台自动检查更新(设置开关绑定它,落到 Sparkle 自己的偏好存储)。
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var lastCheckDate: Date? { controller?.updater.lastUpdateCheckDate }
}
