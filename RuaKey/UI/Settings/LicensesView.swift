import SwiftUI

/// 一个第三方组件的致谢条目。`file` = Resources/Licenses 下许可证全文文件名（nil = 仅署名，无独立全文）。
/// `id` 用 name(条目名天然唯一)——不能用 `UUID()`:父视图任何一次重建都会生成整套新 id,
/// `expanded` 集合里存的旧 id 全部失配,已展开的许可证文本静默塌掉。
struct LicenseEntry: Identifiable {
    var id: String { name }
    let name: String
    let use: String
    let license: String
    let file: String?
}

/// 开源许可 / 致谢页。**纯本地、不联网**——读 bundle 内打包的许可证全文。
/// 从 Settings ▸ About 的「Open-source licenses」入口以 sheet 弹出。
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Set<String> = []

    private let entries: [LicenseEntry] = [
        .init(name: "Sparkle", use: "Auto-update framework", license: "MIT", file: "Sparkle-LICENSE.txt"),
        .init(name: "three.js", use: "Typing Buddy renderer", license: "MIT", file: "ThreeJS-LICENSE.txt"),
        .init(name: "Departure Mono", use: "Display typeface", license: "SIL OFL 1.1", file: "DepartureMono-OFL.txt"),
        .init(name: "Saira Extra Condensed", use: "Menu-bar readout font", license: "SIL OFL 1.1", file: "SairaExtraCondensed-OFL.txt"),
        .init(name: "RuaKey", use: "Original application code", license: "MIT", file: "RuaKey-MIT.txt"),
        .init(name: "Earcut", use: "Triangulation in three.js", license: "ISC", file: "Earcut-ISC.txt"),
        .init(name: "Kubai Icons", use: "UI and chart icons", license: "MIT", file: "Kubai-Icons-MIT.txt"),
        .init(name: "BoutiqueBitmap9x9", use: "CJK display font", license: "OFL + notices", file: "BoutiqueBitmap9x9-OFL.txt"),
        .init(name: "Typing sounds", use: "Recordings via Thock", license: "Source notices", file: "Sound-notices.txt"),
        .init(name: "Mechvibes sounds", use: "Keyboard sounds from Mechvibes (https://mechvibes.com)", license: "CC BY 4.0", file: "Mechvibes-CC-BY-4.0.txt"),
        .init(name: "Mechvibes", use: "Upstream software", license: "MIT", file: "Mechvibes-code-MIT.txt"),
        .init(name: "kbsim", use: "Upstream software", license: "MIT", file: "kbsim-MIT.txt"),
        .init(name: "Type Joy", use: "Upstream software", license: "MIT", file: "Type-Joy-MIT.txt"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("OPEN-SOURCE LICENSES")
                    .font(RKFont.display(16)).foregroundStyle(RKColor.amber)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.plain).foregroundStyle(RKColor.textSecondary)
            }
            .padding(16)
            Rectangle().fill(RKColor.separator).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { e in entryRow(e) }
                }
                .padding(16)
            }
        }
        .frame(width: 520, height: 560)
        .background(RKColor.base)
        .preferredColorScheme(.dark)
    }

    private func entryRow(_ e: LicenseEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(e.name).font(.system(size: 13, weight: .medium)).foregroundStyle(RKColor.textPrimary)
                Spacer()
                Text(e.license).font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
            }
            Text(e.use).font(.system(size: 11)).foregroundStyle(RKColor.textTertiary)
            if let file = e.file {
                Button(expanded.contains(e.id) ? "Hide license" : "Show license") {
                    if expanded.contains(e.id) { expanded.remove(e.id) } else { expanded.insert(e.id) }
                }
                .buttonStyle(.plain).font(RKFont.mono(10)).foregroundStyle(RKColor.amber)
                if expanded.contains(e.id) {
                    Text(Self.licenseText(file))
                        .font(RKFont.mono(10)).foregroundStyle(RKColor.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .rkPanel()
    }

    /// 读 bundle 内许可证全文。资源可能在 `Licenses/` 子目录或被打平到 Resources 根，两处都试。
    private static func licenseText(_ file: String) -> String {
        let name = (file as NSString).deletingPathExtension
        let ext  = (file as NSString).pathExtension
        let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Licenses")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
        guard let url, let s = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "(license file not found in bundle)")
        }
        return s
    }
}
