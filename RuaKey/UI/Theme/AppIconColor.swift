import AppKit
import SwiftUI
import Observation

/// 从 app 图标提取并「调和进深色仪表盘」的主色,按 bundleID 缓存。
///
/// ⚠️ 解析必须异步(2026-07-23 启动卡死 15s 的真根因,别改回同步):取色要打
/// `NSWorkspace.urlForApplication`(LaunchServices)+ `icon(forFile:)`(iconservices)——
/// 两个同步 daemon IPC。daemon 缓存健康时亚毫秒;但 launchservicesd 缓存失效时
/// (log 指纹 `_LSBundleCopyOrCheckNode … returned -43`,反复 Debug 重构建就会搅出来)
/// 单次查询挂数秒。旧实现把它放在 Dashboard 首帧渲染路径(bandColors→body)的主线程上,
/// 实测两段空洞 5.5s + 10.1s = 启动"卡死"15s(spindump "slow hid response",4 实例复现)。
/// 现在 `harmonizedColor` 只同步读缓存,未命中回中性灰占位 + 后台解析,完成后经
/// `Anchor.version` 触发依赖视图重渲换真色(模式同 `AppIconProvider.resolveIcon`)。
@MainActor
enum AppIconColor {
    /// 观察锚:后台解析完成时 version+1。`harmonizedColor` 在 View body 里被调用时读它,
    /// @Observable 的访问跟踪会把调用视图登记为依赖 —— 解析完成自动重渲、灰占位换真色,
    /// 视图侧零改动。
    @Observable
    final class Anchor { var version = 0 }
    static let anchor = Anchor()

    private static var colorCache: [String: Color] = [:]
    private static var inFlight: Set<String> = []

    /// 从图标提取主色相,压成适配深色面板的暗调色(取不到 / 近单色 → 中性灰)。
    /// 同步只碰内存缓存;未命中时先回占位灰、后台解析(见类型注释,别在这里加同步 IPC)。
    static func harmonizedColor(for bundleID: String) -> Color {
        _ = anchor.version   // 登记观察依赖(见 Anchor 注)
        if let hit = colorCache[bundleID] { return hit }
        scheduleResolve(bundleID)
        return RKColor.textTertiary
    }

    /// 后台解析一个 bundleID 的主色;按 id 去重,完成后回 MainActor 写缓存 + 撞锚。
    /// 负结果(无图标/无鲜明色)也缓存成灰,不反复打 LaunchServices。
    private static func scheduleResolve(_ bundleID: String) {
        guard !inFlight.contains(bundleID) else { return }
        inFlight.insert(bundleID)
        Task.detached(priority: .userInitiated) {
            let hue = loadDominantHue(bundleID: bundleID)
            await MainActor.run {
                // 色相保留,饱和度/明度夹进深色仪表盘区间 —— 彼此可分但都压暗、不抢眼。
                colorCache[bundleID] = hue.map { Color(hue: $0, saturation: 0.52, brightness: 0.72) }
                    ?? RKColor.textTertiary
                inFlight.remove(bundleID)
                anchor.version += 1
            }
        }
    }

    /// LaunchServices 查 URL → 取全 rep 原图 → 提主色相。全程后台线程;`NSWorkspace` 这两个
    /// 调用线程安全(同 `AppIconProvider.loadDownsampledIcon` 的既有约定)。原图不落缓存,
    /// 用完即弃 —— 这里只要一个色相。
    private nonisolated static func loadDominantHue(bundleID: String) -> Double? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return dominantHue(of: NSWorkspace.shared.icon(forFile: url.path))
    }

    /// 图标缩到 16×16,跳过近透明/近白/近黑/近灰像素(背景+描边),对剩余鲜明像素按饱和度
    /// 加权求色相圆形均值 → 品牌主色相(0-1);全是灰 → nil。
    /// **在浅色(.aqua)外观下栅格化**:本 app 强制 darkAqua,有深色图标变体的 app 在暗外观下
    /// 会解析出黑/深灰变体污染主色;浅色变体通常是更鲜明的标准图标。
    /// nonisolated:CGContext 自带缓冲 + NSGraphicsContext.current 线程局部,后台安全(不用 lockFocus)。
    private nonisolated static func dominantHue(of image: NSImage) -> Double? {
        let w = 16, h = 16
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        // 在浅色外观下把图标画进缓冲,避免 darkAqua 解析出深色图标变体。
        let render = {
            let gctx = NSGraphicsContext(cgContext: ctx, flipped: false)
            let prev = NSGraphicsContext.current
            NSGraphicsContext.current = gctx
            image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)),
                       from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.current = prev
        }
        if let light = NSAppearance(named: .aqua) {
            light.performAsCurrentDrawingAppearance(render)
        } else {
            render()
        }

        var sumX = 0.0, sumY = 0.0, weight = 0.0
        for i in stride(from: 0, to: raw.count, by: 4) {
            let a = Double(raw[i + 3]) / 255
            guard a > 0.5 else { continue }
            let r = Double(raw[i])     / 255 / a
            let g = Double(raw[i + 1]) / 255 / a
            let b = Double(raw[i + 2]) / 255 / a
            let maxc = max(r, g, b), minc = min(r, g, b)
            let delta = maxc - minc
            let sat = maxc <= 0 ? 0 : delta / maxc
            // 只统计鲜明像素:跳过近灰(低饱和)、近白、近黑。
            guard sat > 0.25, maxc > 0.2, maxc < 0.97, delta > 0 else { continue }
            var hue: Double
            if maxc == r {
                hue = (g - b) / delta
                if hue < 0 { hue += 6 }
            } else if maxc == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            let angle = hue * 2 * Double.pi
            sumX += cos(angle) * sat
            sumY += sin(angle) * sat
            weight += sat
        }
        guard weight > 0 else { return nil }
        var mean = atan2(sumY, sumX) / (2 * Double.pi)
        if mean < 0 { mean += 1 }
        return mean
    }
}
