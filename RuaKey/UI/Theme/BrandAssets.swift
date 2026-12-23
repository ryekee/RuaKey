import SwiftUI
import AppKit

/// 设置预览与 Dock 共用当前安装包内的图像，每个样式在进程内只读取一次。
@MainActor
enum BrandAssets {
    private static var icons: [String: NSImage] = [:]

    static func appIcon(_ id: String) -> NSImage? {
        if let image = icons[id] { return image }
        guard let url = Bundle.main.url(forResource: id, withExtension: "png", subdirectory: "Brand")
                ?? Bundle.main.url(forResource: id, withExtension: "png"),
              let data = try? Data(contentsOf: url),
              let image = NSImage(data: data) else { return nil }
        icons[id] = image
        return image
    }

    /// 琥珀色像素 R。找不到资源时退回 SF Symbol 键盘。
    static let logoAmber: Image = {
        if let url = Bundle.main.url(forResource: "logo-mark-amber", withExtension: "png", subdirectory: "Brand")
            ?? Bundle.main.url(forResource: "logo-mark-amber", withExtension: "png"),
           let ns = NSImage(contentsOf: url) {
            return Image(nsImage: ns)
        }
        return Image(systemName: "keyboard")
    }()
}
