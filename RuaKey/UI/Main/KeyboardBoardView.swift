import SwiftUI

/// 键盘布局渲染引擎（几何）：吃一个 `KBLayout` + 每键 cell 构造闭包，负责簇的
/// 旋转·平移摆位（多数布局单簇绝对坐标；Alice 用 ±10° 旋转簇）。热力图与 KPM 覆盖图共用。
struct KeyboardBoardView<Cell: View>: View {
    let layout: KBLayout
    @ViewBuilder let cell: (KBKey) -> Cell

    static var unit: CGFloat { 34 }      // 1u 步距
    static var pad: CGFloat { 4 }        // 键间隙
    static func kw(_ w: CGFloat) -> CGFloat { w * unit - pad }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.clusters.enumerated()), id: \.offset) { _, cluster in
                clusterView(cluster)
            }
        }
        .frame(width: layout.boardW * Self.unit, height: layout.boardH * Self.unit, alignment: .topLeading)
    }

    @ViewBuilder
    private func clusterView(_ cluster: KBCluster) -> some View {
        let lw = max(cluster.localW, 1) * Self.unit
        let lh = max(cluster.localH, 1) * Self.unit
        ZStack(alignment: .topLeading) {
            ForEach(cluster.keys) { k in
                cell(k)
                    .frame(width: Self.kw(k.w), height: Self.kw(k.h), alignment: .topLeading)
                    .offset(x: k.x * Self.unit, y: k.y * Self.unit)
            }
        }
        .frame(width: lw, height: lh, alignment: .topLeading)
        .rotationEffect(.degrees(cluster.rotation), anchor: .center)
        .offset(x: cluster.centerX * Self.unit - lw / 2,
                y: cluster.centerY * Self.unit - lh / 2)
    }
}
