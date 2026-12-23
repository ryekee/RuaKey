import SwiftUI
import Combine
import AppKit

/// 引导窗口内容:为什么需要权限 + 隐私承诺 → 分步开「输入监控」→ 退出重启生效。
/// Developer ID 正式版的常规流程只需打开 RuaKey 开关；列表里没有时才手动添加。
/// 老 ad-hoc 版迁移后仍 denied 的恢复路径降为 troubleshooting,不再让所有用户先删条目。
/// 实时复探权限只作状态提示;真正生效靠重启(TCC 硬限制),检测到授权后才提供重启。
struct OnboardingView: View {
    var onClose: () -> Void
    // 状态提示用静默查询(IOHIDCheckAccess):1.5s 轮询别每次建整个 IOHIDManager,
    // 也不该由本视图触发 TCC 弹窗(那是 start/请求流程的事)。
    // ⚠️ 查询必须走后台线程:IOHIDCheckAccess 是同步 TCC IPC,正常亚毫秒,但**睡醒后 tccd
    // 拥塞时单次能挂 10-15s** —— 2026-07-23 本视图在主线程的轮询把 app 连环卡死
    // (spindump "slow hid response" ~15s × 4 个实例,用户连杀三次)。首值也不许同步查。
    // `checking` 防堆积:拥塞时跳拍,不往后台叠更多阻塞调用。
    @State private var granted = false
    @State private var showHelp = false
    @State private var launchFailed = false
    @State private var checking = false
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private func refreshGranted() {
        guard !checking else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let ok = PermissionsChecker.checkAccessQuietly()
            DispatchQueue.main.async {
                granted = ok
                checking = false
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("ENABLE RUAKEY")
                .font(RKFont.display(22)).foregroundStyle(RKColor.domKeys)
            Text("RuaKey knows how you type, never what you type. Your keystrokes stay on this Mac and never get uploaded. To count them per keyboard, it needs macOS Input Monitoring.")
                .font(.system(size: 13)).foregroundStyle(RKColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .padding(.top, 10)

            if granted {
                statusRow.padding(.top, 20)
            } else {
                Text("Turn on RuaKey in the list")
                    .font(RKFont.mono(12)).foregroundStyle(RKColor.textPrimary)
                    .padding(.top, 20)
                DisclosureGroup(isExpanded: $showHelp) {
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        } label: {
                            HStack {
                                Text("Use + to add this copy of RuaKey")
                                RKIcon(name: "arrow.up.forward", size: 11, color: RKColor.amber)
                            }.foregroundStyle(RKColor.amber)
                        }
                        .buttonStyle(RKIconPressStyle())
                        legacyRecovery
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Can’t find RuaKey?").foregroundStyle(RKColor.textSecondary)
                }
                .font(RKFont.mono(11))
                .padding(.top, 14)
            }
            Spacer(minLength: 12)
            if launchFailed {
                Text("Quit and relaunch to apply")
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.stPaused)
            }
            footer.padding(.top, 14)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RKColor.base)
        .focusEffectDisabled()
        .onReceive(timer) { _ in refreshGranted() }
        .onAppear { refreshGranted() }
    }

    private var legacyRecovery: some View {
        Text("// " + String(localized: "Still denied after upgrading from a legacy build? Remove the old RuaKey entry once, then add the current app."))
            .font(RKFont.mono(10))
            .foregroundStyle(RKColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)
    }

    // MARK: - Status + footer

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle().fill(RKColor.stLive).frame(width: 8, height: 8)
            Text("Permission granted. Relaunch to start")
                .font(RKFont.mono(11)).foregroundStyle(RKColor.stLive)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { onClose() } label: {
                Text("Later").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(RKColor.textTertiary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            Spacer()
            Button {
                if granted { relaunch() }
                else { PermissionsChecker.openInputMonitoringSettings() }
            } label: {
                HStack(spacing: 6) {
                    RKIcon(name: granted ? "arrow.clockwise" : "arrow.up.forward", size: 12, color: RKColor.base)
                    Text(granted ? "Restart and start listening" : "Open Input Monitoring settings")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(RKColor.base)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 6).fill(RKColor.domKeys))
            }
            .buttonStyle(RKIconPressStyle())
        }
    }

    private func relaunch() {
        // 等本进程**真正退出**后再 open(不能 `open -n` 直接抢跑:新旧实例会短暂共存,
        // 同时打开同一份 SwiftData store、重复注册 Carbon 热键、菜单栏出现两个图标)。
        // pid/path 走 sh 位置参数($1/$2),不插值进脚本字符串——路径含 `"`/`$`/反引号时
        // 双引号包裹会破壳。轮询带 ~30s 上限:terminate 被拦(如 Sparkle 正在装更新)时
        // 这个 sh 不该永远活着 0.1s 一拍空转。
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = Bundle.main.bundleURL.path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c",
            #"n=0; while /bin/kill -0 "$1" 2>/dev/null; do n=$((n+1)); [ "$n" -ge 300 ] && exit 1; /bin/sleep 0.1; done; /usr/bin/open "$2" --args --resume-after-grant"#,
            "sh", String(pid), path]
        do { try task.run() } catch { launchFailed = true; return }
        NSApp.terminate(nil)
    }
}
