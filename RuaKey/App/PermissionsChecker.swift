import Foundation
import IOKit
import IOKit.hid

/// 探测 Input Monitoring 权限是否已授予。
enum PermissionsChecker {
    /// 直接请求 Input Monitoring。不要用 IOHIDManagerOpen 探测：Karabiner 独占设备时，
    /// manager 可能返回 `kIOReturnExclusiveAccess`，把「设备占用」误判成「用户未授权」。
    static func probeInputMonitoring() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    /// 真·静默查询(绝不弹 TCC、不建 manager)——onboarding 的 1.5s 轮询用这个。
    static func checkAccessQuietly() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Only foreground auto-start or an explicit user action may register the app
    /// with TCC. Never trigger a prompt during login, updates or periodic polling.
    static func initialAccess(requestIfUnknown: Bool) -> Bool {
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        if requestIfUnknown && access == kIOHIDAccessTypeUnknown {
            return probeInputMonitoring()
        }
        return access == kIOHIDAccessTypeGranted
    }

    @MainActor static func openInputMonitoringSettings() {
        Task {
            _ = await Task.detached(priority: .userInitiated) {
                initialAccess(requestIfUnknown: true)
            }.value
            openSettingsPane()
        }
    }

    @MainActor private static func openSettingsPane() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
        NSWorkspace.shared.open(url)
    }
}

#if canImport(AppKit)
import AppKit
#endif
