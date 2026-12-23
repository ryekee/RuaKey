import AppKit
import SwiftUI

/// 把 bundle ID 解析成 app 的 Dock 图标。**纯本地、只读 LaunchServices**——不涉网络、不碰用户
/// 输入数据,只是把我们已经存的 bundleID 渲染成图标。解析(碰磁盘)在后台线程做,结果重绘成
/// 64px 单 rep 小图再按 bundleID 缓存——不 pin 原图最高 1024px 的全套 rep;解析不到(未安装 /
/// 已卸载 / 辅助进程没 .app)缓存为 nil,视图层回退到占位符。同 bundleID 的在途解析按 id 合并,
/// 列表首渲不会为重复 id 打多次 LaunchServices。
@MainActor
enum AppIconProvider {
    /// 缓存位图的像素边长——视图最大画到 22pt(@2x = 44px),64px 富余。
    /// nonisolated:不可变 Sendable 常量,后台降采样线程要读。
    private nonisolated static let cachePixelSize = 64
    /// `.some(nil)` = 查过但没有图标(缓存未命中与缓存为空区分开,避免反复打 LaunchServices)。
    private static var cache: [String: NSImage?] = [:]
    /// 在途解析任务,按 bundleID 去重(读写都在 MainActor 上)。
    private static var inFlight: [String: Task<NSImage?, Never>] = [:]

    /// 同步读缓存,不触发解析——body 里用,行复用/重渲染时命中直接出图、不闪占位。
    static func cachedIcon(for bundleID: String) -> NSImage? {
        cache[bundleID] ?? nil
    }

    /// 异步解析:LaunchServices 查询 + 降采样都在后台线程,完成后回 MainActor 写缓存(含负结果)。
    static func resolveIcon(for bundleID: String) async -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        if let running = inFlight[bundleID] { return await running.value }
        let task = Task.detached(priority: .userInitiated) {
            loadDownsampledIcon(bundleID: bundleID)
        }
        inFlight[bundleID] = task
        let image = await task.value
        cache[bundleID] = image     // image 为 nil 也存(.some(nil)),负结果不再重查
        inFlight[bundleID] = nil
        return image
    }

    // ⚠️ 这里刻意**没有**同步解析方法:urlForApplication/icon(forFile:) 是 LaunchServices/
    // iconservices 同步 IPC,daemon 缓存失效时单次挂数秒 —— 曾经的同步取图标路径放在首帧
    // 渲染上,是 2026-07-23 启动卡死 15s 的根因(详见 AppIconColor 头注)。一律走 resolveIcon。

    // MARK: - 后台解析 + 降采样(不碰 MainActor 状态)

    /// LaunchServices 查 URL → 取图标 → 重绘成 64px 位图。`NSWorkspace` 这两个调用线程安全;
    /// 栅格化走 CGContext,**不用 lockFocus**(那是主线程专属)。
    private nonisolated static func loadDownsampledIcon(bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return downsample(NSWorkspace.shared.icon(forFile: url.path), to: cachePixelSize)
    }

    /// 把带全套 rep(可到 1024px)的图标重绘成 `px` 见方的单 rep 位图,内存里只留小图。
    private nonisolated static func downsample(_ image: NSImage, to px: Int) -> NSImage? {
        var rect = CGRect(x: 0, y: 0, width: px, height: px)
        var cg: CGImage?
        // 显式在 darkAqua 下选 rep——app 强制深色,别让后台线程外观不定导致图标变体漂移。
        let extract = { cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) }
        if let dark = NSAppearance(named: .darkAqua) {
            dark.performAsCurrentDrawingAppearance(extract)
        } else {
            extract()
        }
        guard let source = cg,
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: px, height: px))
        guard let scaled = ctx.makeImage() else { return nil }
        // size 按 @2x 折成 pt;视图端 .resizable 定死 frame,这里只求一个合理点值。
        return NSImage(cgImage: scaled, size: NSSize(width: px / 2, height: px / 2))
    }
}

/// App 图标视图 —— 首帧先出占位方块(与解析不到的回退同款),后台解析完成后换真图;
/// 解析不到保持占位,终端皮肤一致、不在布局里同步碰 LaunchServices。
struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 18

    /// 解析结果(带归属 id,防同一视图换 bundleID 时闪上一张图);真源是 Provider 缓存。
    @State private var resolved: (bundleID: String, icon: NSImage)?

    var body: some View {
        Group {
            if let icon = displayIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
            } else {
                RoundedRectangle(cornerRadius: size * 0.22)
                    .fill(RKColor.elevated)
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.22)
                            .strokeBorder(RKColor.border, lineWidth: 1)
                    )
                    .overlay(RKIcon(name: "app.dashed", size: size * 0.62, color: RKColor.textTertiary))
            }
        }
        .task(id: bundleID) {
            guard let icon = await AppIconProvider.resolveIcon(for: bundleID) else { return }
            resolved = (bundleID, icon)
        }
    }

    /// 先取本视图解析结果(建立对 `resolved` 的渲染依赖),再同步读共享缓存(行复用不闪占位)。
    private var displayIcon: NSImage? {
        if let (id, icon) = resolved, id == bundleID { return icon }
        return AppIconProvider.cachedIcon(for: bundleID)
    }
}
