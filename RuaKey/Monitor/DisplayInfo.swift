import CoreGraphics

/// 活动显示器的几何信息 —— 采集线程（量化点击到「哪块屏 + 屏内网格」）和 UI
/// （还原多屏排布画画板）共用。纯 CoreGraphics，不碰 AppKit / NSScreen，所以
/// 后台线程也能安全调用。屏幕名字（"Built-in" / "UP27Q2"）由 UI 层用 NSScreen
/// 单独解析，不在这里。
///
/// 坐标系：`CGDisplayBounds` 和 `CGEvent.location` 都用「全局显示坐标」——原点在
/// 主屏左上、Y 向下、主屏在 (0,0)，左 / 上方的屏幕原点可以是负数。两者同坐标系，
/// 因此点击命中测试 + 归一化可以直接做，不需要翻 Y。
enum DisplayInfo {
    struct Screen: Equatable {
        let key: String            // 稳定 ID：vendor-model-serial
        let displayID: CGDirectDisplayID
        let bounds: CGRect         // 全局坐标，top-left 原点，Y 向下（points）
        let isBuiltin: Bool
    }

    /// 一块屏的稳定标识。同型号两块外接屏会撞 key（serial 多为 0），极少见，接受。
    static func key(for id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static func activeScreens() -> [Screen] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            Screen(
                key: key(for: id),
                displayID: id,
                bounds: CGDisplayBounds(id),
                isBuiltin: CGDisplayIsBuiltin(id) != 0
            )
        }
    }

    /// 所有屏幕的并集矩形（含屏间偏移留下的死区）。
    static func union(of screens: [Screen]) -> CGRect {
        screens.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    /// 命中测试：点落在哪块屏里。落空（边界 / 理论死区）时返回 nil，调用方自己兜底。
    static func screen(containing point: CGPoint, in screens: [Screen]) -> Screen? {
        screens.first { $0.bounds.contains(point) }
    }

    /// 离 point 最近的屏(按到 bounds 的距离)。给命中落空时兜底——点击坐标恰好等于屏幕
    /// 右/下边界值、或落在多屏排布死区时,`contains` 不含 maxX/maxY 边会落空;固定兜底到
    /// 内置屏会把别的屏的边缘点击错算到内置屏边缘。
    static func nearestScreen(to point: CGPoint, in screens: [Screen]) -> Screen? {
        screens.min { distanceSquared(point, to: $0.bounds) < distanceSquared(point, to: $1.bounds) }
    }

    private static func distanceSquared(_ p: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
