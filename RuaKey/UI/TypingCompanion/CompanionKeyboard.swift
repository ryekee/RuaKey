import CoreGraphics
import Foundation

/// Privacy-safe bridge between RuaKey's physical `KBLayout` definitions and the
/// 3D BuddyScene keyboard (`window.ruaBuddy.setLayout` / `pressKey`).
///
/// Only abstract layout geometry and opaque integer key indices are exposed to JS.
/// Key labels, character strings, help text, and raw HID usage codes never cross the bridge.
struct CompanionKeyboard: Equatable {
    struct KeySpec: Encodable, Equatable {
        let i: Int
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        let control: Bool
        let space: Bool
    }

    struct ClusterSpec: Encodable, Equatable {
        let localW: Double
        let localH: Double
        let centerX: Double
        let centerY: Double
        let rotation: Double
        let keys: [KeySpec]
    }

    struct LayoutSpec: Encodable, Equatable {
        let id: String
        let boardW: Double
        let boardH: Double
        let clusters: [ClusterSpec]
    }

    let layoutID: String
    let layoutSpec: LayoutSpec
    let keyCount: Int
    private let indexByCode: [UInt64: Int]
    private let normalizedByIndex: [CGPoint]

    init(layout: KBLayout) {
        layoutID = layout.id
        var clusters: [ClusterSpec] = []
        var codes: [UInt64: Int] = [:]
        var rawPositions: [CGPoint] = []
        var nextIndex = 0

        let halfW = Double(layout.boardW) * 0.5
        let halfH = Double(layout.boardH) * 0.5

        for cluster in layout.clusters {
            let cx = Double(cluster.centerX)
            let cy = Double(cluster.centerY)
            let lw = Double(cluster.localW)
            let lh = Double(cluster.localH)
            let rotRad = cluster.rotation * .pi / 180.0
            let cosR = cos(rotRad)
            let sinR = sin(rotRad)

            var keySpecs: [KeySpec] = []
            keySpecs.reserveCapacity(cluster.keys.count)

            for key in cluster.keys {
                let index = nextIndex
                nextIndex += 1

                let isSpace = key.page == 0x07 && key.usage == 0x2C
                let isControl = !isSpace && (key.w > 1 || !(0x04...0x38).contains(key.usage))
                keySpecs.append(KeySpec(
                    i: index,
                    x: Double(key.x),
                    y: Double(key.y),
                    w: Double(key.w),
                    h: Double(key.h),
                    control: isControl,
                    space: isSpace
                ))

                let primary = Self.code(key.page, key.usage)
                if codes[primary] == nil { codes[primary] = index }
                if let altPage = key.altPage, let altUsage = key.altUsage {
                    codes[Self.code(altPage, altUsage)] = index
                }

                // Project to dog-facing board coordinates matching `desk-props.js`:
                // user left -> screen-right (+X), user bottom/space -> near dog (-Z).
                let lx = Double(key.x + key.w * 0.5) - lw * 0.5
                let ly = Double(key.y + key.h * 0.5) - lh * 0.5
                let bx = cx + lx * cosR - ly * sinR
                let by = cy + lx * sinR + ly * cosR
                rawPositions.append(CGPoint(x: halfW - bx, y: halfH - by))
            }

            clusters.append(ClusterSpec(
                localW: lw,
                localH: lh,
                centerX: cx,
                centerY: cy,
                rotation: cluster.rotation,
                keys: keySpecs
            ))
        }

        layoutSpec = LayoutSpec(
            id: layout.id,
            boardW: Double(layout.boardW),
            boardH: Double(layout.boardH),
            clusters: clusters
        )
        keyCount = nextIndex
        indexByCode = codes

        let minX = rawPositions.map(\.x).min() ?? 0
        let maxX = rawPositions.map(\.x).max() ?? 1
        let minY = rawPositions.map(\.y).min() ?? 0
        let maxY = rawPositions.map(\.y).max() ?? 1
        let spanX = max(0.001, maxX - minX)
        let spanY = max(0.001, maxY - minY)
        normalizedByIndex = rawPositions.map { pt in
            CGPoint(x: (pt.x - minX) / spanX, y: (pt.y - minY) / spanY)
        }
    }

    func keyIndex(page: UInt32, usage: UInt32) -> Int? {
        indexByCode[Self.code(page, usage)]
    }

    /// Normalized dog-facing coordinates: `x` in `0...1` (screen-left to screen-right),
    /// `y` in `0...1` (spacebar nearest dog to far function/number row).
    func normalizedPosition(forKeyIndex index: Int) -> CGPoint? {
        guard normalizedByIndex.indices.contains(index) else { return nil }
        return normalizedByIndex[index]
    }

    func layoutSpecJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(layoutSpec),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    private static func code(_ page: UInt32, _ usage: UInt32) -> UInt64 {
        (UInt64(page) << 32) | UInt64(usage)
    }
}
