import SwiftUI

/// v3.1 新增 hero 图表(径向 / 排行族)—— 源真 `design/ruakey_design_remaster/ds/charts-{core,extra}.js`。
/// 全部 Canvas 手绘、域色 ramp 上色(B 轨色绝不填充)、记录刻度用 achGold;入场走 opacity+scale grow-in
/// (基态即终值,reduced-motion 下直接呈现)。hover 走十字/段高亮 + `rkReadoutLabel` 统一读数。

// MARK: - AnimatableVector — 让 Shape 的多值几何随数据变化插值(Canvas 不会插值)

/// 一组 Double 的 `VectorArithmetic`,作 Shape 的 `animatableData`,使切日期/range 时
/// 多边形/曲线从旧形状平滑 morph 到新形状(而非硬切)。长度不等时按较长者补 0。
struct AnimatableVector: VectorArithmetic {
    var values: [Double]
    init(_ values: [Double] = []) { self.values = values }
    static var zero: AnimatableVector { AnimatableVector([]) }
    private static func zip(_ l: [Double], _ r: [Double], _ op: (Double, Double) -> Double) -> [Double] {
        let n = Swift.max(l.count, r.count)
        return (0..<n).map { op($0 < l.count ? l[$0] : 0, $0 < r.count ? r[$0] : 0) }
    }
    static func + (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { AnimatableVector(zip(l.values, r.values, +)) }
    static func - (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { AnimatableVector(zip(l.values, r.values, -)) }
    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}

// MARK: - 极坐标 / 弧 helper(deg = 从正上方顺时针的钟面角度)

/// 钟面角度(0=正上、顺时针)→ 画布坐标点。
private func rkPolar(_ c: CGPoint, _ r: CGFloat, _ deg: Double) -> CGPoint {
    let a = (deg - 90) * .pi / 180
    return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
}

/// 钟面角度区间 [a0, a1] 的弧 Path。SwiftUI 角度系 = 钟面角 − 90(y 向下,clockwise:false 即视觉顺时针)。
private func rkArc(_ c: CGPoint, _ r: CGFloat, _ a0: Double, _ a1: Double) -> Path {
    var p = Path()
    p.addArc(center: c, radius: r, startAngle: .degrees(a0 - 90), endAngle: .degrees(a1 - 90), clockwise: false)
    return p
}

/// 画布坐标点 → 钟面角度(0…360,0=正上、顺时针)。
private func rkClockDeg(_ c: CGPoint, _ p: CGPoint) -> Double {
    var d = atan2(p.y - c.y, p.x - c.x) * 180 / .pi + 90
    if d < 0 { d += 360 }
    return d
}

// MARK: - RKHBar — 横向条形排行(替代清一色进度条)

struct RKHBarRow: Identifiable {
    let id = UUID()
    let label: String
    let value: Int
    var sub: String? = nil    // 可选副标(如 "32% of total")
}

/// 横向条形排行。`categorical` → 各行按排名取 cat1…5(Other 归 catOther);否则统一 `domain`。
/// 标签左、井底轨道 + 域色条、值右;hover 提亮该行 + 浮读数。条从左生长。
struct RKHBar: View {
    let rows: [RKHBarRow]
    var domain: Color = RKColor.domKeys
    var categorical: Bool = false
    var rowHeight: CGFloat = 34
    var labelWidth: CGFloat = 92
    var valueWidth: CGFloat = 72
    @State private var grow = false
    @State private var hover: Int? = nil

    var body: some View {
        let maxV = max(rows.map(\.value).max() ?? 1, 1)
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                let c = color(rank: i, label: r.label)
                HStack(spacing: 10) {
                    Text(r.label)
                        .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: labelWidth, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(RKColor.well).frame(height: 10)
                            Capsule().fill(c)
                                .frame(width: max(grow ? geo.size.width * CGFloat(r.value) / CGFloat(maxV) : 0,
                                                  r.value > 0 ? 4 : 0),
                                       height: 10)
                                .brightness(hover == i ? 0.3 : 0)
                        }
                        .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: rowHeight)
                    Text(r.value.formatted(.number))
                        .font(RKFont.mono(12, weight: .semibold)).foregroundStyle(RKColor.textPrimary)
                        .frame(width: valueWidth, alignment: .trailing)
                }
                .frame(height: rowHeight)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hover = i } else if hover == i { hover = nil }
                }
            }
        }
        .onAppear { withAnimation(RKMotion.grow) { grow = true } }
    }

    private func color(rank: Int, label: String) -> Color {
        if label == "Other" || label == String(localized: "Other") { return RKColor.catOther }   // 调用方可能传本地化后的 "Other"
        return categorical ? RKColor.cat(rank) : domain
    }
}

// MARK: - RKDonut — 环形占比 + 中心读数 + hover 段放大

struct RKDonutSeg: Identifiable {
    let id = UUID()
    let label: String
    let value: Int
    var color: Color? = nil   // 不传则按序取 cat
}

/// 环形占比。中心读数(总数 / hover 段值);hover 段加粗 +6、其余压暗。段色默认 cat 序列。
/// `selection` 传入时与外部(如图例)**双向联动**:hover 弧写它、hover 图例写它,两边都读它高亮同一段。
struct RKDonut: View {
    let segs: [RKDonutSeg]
    var size: CGFloat = 180
    var centerLabel: String = String(localized: "TOTAL")
    var selection: Binding<Int?>? = nil
    private let sw: CGFloat = 24
    @State private var grow = false
    @State private var internalHover: Int? = nil

    private var hover: Int? { selection?.wrappedValue ?? internalHover }
    private func setHover(_ v: Int?) {
        if let selection { selection.wrappedValue = v } else { internalHover = v }
    }

    var body: some View {
        let total = max(segs.reduce(0) { $0 + $1.value }, 1)
        ZStack {
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let r = sz.width / 2 - 16
                var a = 0.0
                for (i, seg) in segs.enumerated() {
                    let sweep = Double(seg.value) / Double(total) * 360
                    guard sweep > 0 else { continue }
                    let col = seg.color ?? RKColor.cat(i)
                    let isHov = hover == i
                    let op = (hover == nil || isHov) ? 1.0 : 0.25
                    let w = isHov ? sw + 6 : sw
                    // 小扇区也保留可见弧长
                    let pad = min(1.5, sweep * 0.12)
                    ctx.stroke(rkArc(c, r, a + pad, a + sweep - pad),
                               with: .color(col.opacity(op)),
                               style: StrokeStyle(lineWidth: w, lineCap: .butt))
                    a += sweep
                }
            }
            VStack(spacing: 2) {
                let selected = hover.flatMap { segs.indices.contains($0) ? segs[$0].value : nil }
                let centerValue = selected ?? total
                let centerText = selected.map { (Double($0) / Double(total)).formatted(.percent.precision(.fractionLength(0))) } ?? centerLabel
                Text(centerValue.formatted(.number))
                    .font(RKFont.display(RKFont.RKType.d2)).foregroundStyle(RKColor.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.4)                 // 大数缩放,不突破圆环
                    .frame(maxWidth: size - 2 * sw - 16)                  // 限定在圆环内径内
                Text(centerText)
                    .font(RKFont.mono(9)).tracking(1).foregroundStyle(RKColor.textTertiary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: size - 2 * sw - 12)
            }
            .animation(.easeOut(duration: 0.12), value: hover)
        }
        .frame(width: size, height: size)
        .opacity(grow ? 1 : 0)
        .scaleEffect(grow ? 1 : 0.96)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                let c = CGPoint(x: size / 2, y: size / 2)
                let r = size / 2 - 16
                let dist = hypot(pt.x - c.x, pt.y - c.y)
                guard dist > r - 16, dist < r + 16 else { setHover(nil); return }
                let deg = rkClockDeg(c, pt)
                var a = 0.0
                for (i, seg) in segs.enumerated() {
                    let sweep = Double(seg.value) / Double(total) * 360
                    if deg >= a && deg < a + sweep { setHover(i); return }
                    a += sweep
                }
                setHover(nil)
            case .ended: setHover(nil)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.48)) { grow = true } }
    }
}

// MARK: - RKGauge — 径向仪表(Live KPM):240° 弧 + achGold 记录刻度

/// 240° 径向仪表。单色域色填充弧(微辉光)+ 12 格刻度 + 可选 achGold 记录刻度;中心大号读数 + 标签。
struct RKGauge: View {
    let value: Int
    let max: Int
    var record: Int? = nil
    var size: CGFloat = 200
    var label: String = String(localized: "LIVE KPM")
    var domain: Color = RKColor.domKeys
    @State private var grow = false

    private let a0 = -120.0, a1 = 120.0

    var body: some View {
        let frac = Swift.max(0, Swift.min(Double(value) / Double(Swift.max(max, 1)), 1))
        Canvas { ctx, sz in
            // ⚠ cy 必须用 width(=size)算,不能用 height(=size·0.82,较小)——否则 r(基于 width)
            // 比可用高度大,240° 弧的顶端会溢出画布顶被裁(见 #2)。圆心略下移给弧顶留白。
            let c = CGPoint(x: sz.width / 2, y: sz.width / 2 + 6)
            let r = sz.width / 2 - 16
            // 轨道
            ctx.stroke(rkArc(c, r, a0, a1), with: .color(RKColor.well),
                       style: StrokeStyle(lineWidth: 12, lineCap: .round))
            // 刻度
            for i in 0...12 {
                let ang = a0 + Double(i) / 12 * (a1 - a0)
                var t = Path(); t.move(to: rkPolar(c, r - 11, ang)); t.addLine(to: rkPolar(c, r - 16, ang))
                ctx.stroke(t, with: .color(RKColor.textTertiary.opacity(0.5)), lineWidth: 1)
            }
            // 填充弧(域色 + 微辉光)
            if frac > 0 {
                let fill = rkArc(c, r, a0, a0 + frac * (a1 - a0))
                ctx.addFilter(.shadow(color: domain.opacity(0.4), radius: 5))
                ctx.stroke(fill, with: .color(domain), style: StrokeStyle(lineWidth: 12, lineCap: .round))
            }
            // 记录刻度(achGold)
            if let record, max > 0 {
                let ang = a0 + Swift.min(Double(record) / Double(max), 1) * (a1 - a0)
                var t = Path(); t.move(to: rkPolar(c, r + 9, ang)); t.addLine(to: rkPolar(c, r - 9, ang))
                ctx.stroke(t, with: .color(RKColor.achGold), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
        }
        .overlay {
            VStack(spacing: 0) {
                Text(value.formatted(.number))
                    .font(RKFont.display(RKFont.RKType.d2)).foregroundStyle(domain)
                    .contentTransition(.numericText())
                    .animation(RKMotion.grow, value: value)
                Text(label)
                    .font(RKFont.mono(10, weight: .semibold)).tracking(1).foregroundStyle(RKColor.textTertiary)
            }
            // 圆心(cy=width/2+6)在 frame(高 size·0.82)中心之下,把读数下移对齐到圆心。
            .offset(y: size * 0.09 + 4)
        }
        .frame(width: size, height: size * 0.82)   // 给 240° 弧端点 + 描边留足下边距
        .opacity(grow ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.6)) { grow = true } }
    }
}

// MARK: - RKClock — 径向时钟:24h 节奏绕成钟面

/// 24 根径向柱绕成钟面,长度 = 该小时击键量、色 = `ramp(domain, 0.3+t·0.7)`。0/6/12/18 钟点标 + 中心标签。
/// hover 高亮该小时并浮出读数。
struct RKClock: View {
    let hours: [Int]          // 长度 24
    var domain: Color = RKColor.domKeys
    var size: CGFloat = 230
    var label: String = String(localized: "24H RHYTHM")
    @State private var grow = false
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero

    var body: some View {
        let maxV = max(hours.max() ?? 1, 1)
        ZStack {
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let r0 = sz.width * 0.18, r1 = sz.width / 2 - 22
                // 中心圈
                let ir = r0 - 6
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - ir, y: c.y - ir, width: 2 * ir, height: 2 * ir)),
                           with: .color(RKColor.border), lineWidth: 1)
                for (hh, v) in hours.enumerated() {
                    let ang = Double(hh) / 24 * 360
                    let t = Double(v) / Double(maxV)
                    let rr = r0 + t * (r1 - r0)
                    var bar = Path(); bar.move(to: rkPolar(c, r0, ang)); bar.addLine(to: rkPolar(c, rr, ang))
                    let col = RKColor.ramp(domain, 0.3 + t * 0.7)
                    ctx.stroke(bar, with: .color(col), style: StrokeStyle(lineWidth: sz.width * 0.045, lineCap: .round))
                    if hover == hh {   // 辉光只罩这一根:filter 必须在 stroke 前、且隔离在 drawLayer 内,否则会染到后续小时/标签
                        ctx.drawLayer { g in
                            g.addFilter(.shadow(color: col.opacity(0.6), radius: 3))
                            g.stroke(bar, with: .color(col), style: StrokeStyle(lineWidth: sz.width * 0.045, lineCap: .round))
                        }
                    }
                }
                for hh in [0, 6, 12, 18] {
                    let p = rkPolar(c, r1 + 13, Double(hh) / 24 * 360)
                    ctx.draw(Text(String(format: "%02d", hh)).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary), at: p)
                }
                ctx.draw(Text(label).font(RKFont.mono(9, weight: .semibold)).foregroundStyle(RKColor.textTertiary), at: c)
            }
            if let h = hover, hours.indices.contains(h) {
                rkReadoutLabel(hours[h].formatted(.number), coord: String(format: "%02d:00", h))
                    .position(x: min(max(hoverPt.x, 28), size - 28), y: max(hoverPt.y - 18, 12))
            }
        }
        .frame(width: size, height: size)
        .opacity(grow ? 1 : 0)
        .scaleEffect(grow ? 1 : 0.96)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                let c = CGPoint(x: size / 2, y: size / 2)
                let r0 = size * 0.18, r1 = size / 2 - 22
                let dist = hypot(pt.x - c.x, pt.y - c.y)
                guard dist >= r0 - 4, dist <= r1 + 8 else { hover = nil; return }
                hover = Int((rkClockDeg(c, pt) / 360 * 24).rounded()) % 24
            case .ended: hover = nil
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.48)) { grow = true } }
    }
}

// MARK: - RKRadar — 雷达画像(you 域色面 vs 灰虚线基线)

struct RKRadarAxis: Identifiable {
    let id = UUID()
    let label: String
    let you: Double           // 0…1
    let ref: Double           // 0…1
}

/// 多维画像雷达。三圈网格 + 轴辐;基线(ref)灰色虚线面、you 域色填充面 + 顶点点 + 轴标。
/// hover 顶点放大并浮出 you / baseline 读数。
struct RKRadar: View {
    let axes: [RKRadarAxis]
    var domain: Color = RKColor.domKeys
    var size: CGFloat = 240
    @State private var grow = false
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero

    private let margin: CGFloat = 36

    var body: some View {
        // 空轴不画:钳 n=1 反而让下面 0..<n 取 axes[0] 越界
        if axes.isEmpty { EmptyView() } else { content }
    }

    @ViewBuilder private var content: some View {
        let n = axes.count
        let youVals = axes.map(\.you)   // 数据变化 → 下面 Shape 的 animatableData morph
        ZStack {
            // 静态层:网格圈 / 轴辐 / baseline 灰虚线 / 轴标(不随数据 morph)。
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let R = sz.width / 2 - margin
                func P(_ i: Int, _ t: Double) -> CGPoint { rkPolar(c, R * CGFloat(t), Double(i) / Double(n) * 360) }
                for ring in [0.33, 0.66, 1.0] {
                    ctx.stroke(closedPath((0..<n).map { P($0, ring) }), with: .color(RKColor.border), lineWidth: 1)
                }
                for i in 0..<n {
                    var p = Path(); p.move(to: c); p.addLine(to: P(i, 1))
                    ctx.stroke(p, with: .color(RKColor.separator), lineWidth: 1)
                }
                let refP = closedPath((0..<n).map { P($0, axes[$0].ref) })
                ctx.fill(refP, with: .color(RKColor.textTertiary.opacity(0.12)))
                ctx.stroke(refP, with: .color(RKColor.textTertiary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                for i in 0..<n {
                    let lp = P(i, 1.22)
                    ctx.draw(Text(axes[i].label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(RKColor.textTertiary), at: lp)
                }
            }
            // you 层:area 填充 + 描边 + 顶点,走 Shape + AnimatableVector → 切日期/range 时平滑 morph。
            RadarPolyShape(values: youVals, n: n, margin: margin)
                .fill(domain.opacity(0.18))
                .animation(RKMotion.grow, value: youVals)
            RadarPolyShape(values: youVals, n: n, margin: margin)
                .stroke(domain, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                .shadow(color: domain.opacity(0.25), radius: 8)
                .animation(RKMotion.grow, value: youVals)
            RadarDotsShape(values: youVals, n: n, margin: margin, hover: hover)
                .fill(domain)
                .animation(RKMotion.grow, value: youVals)
            if let h = hover, axes.indices.contains(h) {
                radarTip(axes[h]).position(x: min(max(hoverPt.x, 40), size - 40), y: max(hoverPt.y - 24, 14))
            }
        }
        .frame(width: size, height: size)
        .opacity(grow ? 1 : 0)
        .scaleEffect(grow ? 1 : 0.96)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                let c = CGPoint(x: size / 2, y: size / 2)
                let R = size / 2 - margin   // 与 Canvas 网格 / RadarPolyShape 同口径,别再硬编 36
                var best = -1; var bestD = CGFloat.infinity
                for i in 0..<n {
                    let v = rkPolar(c, R * CGFloat(axes[i].you), Double(i) / Double(n) * 360)
                    let d = hypot(pt.x - v.x, pt.y - v.y)
                    if d < bestD { bestD = d; best = i }
                }
                hover = bestD < 22 ? best : nil
            case .ended: hover = nil
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.48)) { grow = true } }
    }

    private func closedPath(_ pts: [CGPoint]) -> Path {
        var p = Path()
        for (i, pt) in pts.enumerated() { if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
        p.closeSubpath()
        return p
    }
}

/// you 多边形(填充 / 描边共用)。`animatableData` = 各轴值向量 → 数据变化时插值 morph。
private struct RadarPolyShape: Shape {
    var values: [Double]
    let n: Int
    let margin: CGFloat
    var animatableData: AnimatableVector {
        get { AnimatableVector(values) }
        set { values = newValue.values }
    }
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let R = rect.width / 2 - margin
        var p = Path()
        for i in 0..<n {
            let v = i < values.count ? values[i] : 0
            let pt = rkPolar(c, R * CGFloat(v), Double(i) / Double(n) * 360)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// you 顶点圆点(hover 的那个放大)。`animatableData` = 各轴值向量 → 与多边形同步 morph。
private struct RadarDotsShape: Shape {
    var values: [Double]
    let n: Int
    let margin: CGFloat
    var hover: Int?
    var animatableData: AnimatableVector {
        get { AnimatableVector(values) }
        set { values = newValue.values }
    }
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let R = rect.width / 2 - margin
        var p = Path()
        for i in 0..<n {
            let v = i < values.count ? values[i] : 0
            let pt = rkPolar(c, R * CGFloat(v), Double(i) / Double(n) * 360)
            let rr: CGFloat = hover == i ? 5 : 3.5
            p.addEllipse(in: CGRect(x: pt.x - rr, y: pt.y - rr, width: 2 * rr, height: 2 * rr))
        }
        return p
    }
}

extension RKRadar {

    private func radarTip(_ a: RKRadarAxis) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 5) {
                Circle().fill(domain).frame(width: 6, height: 6)
                Text("\(Int((a.you * 100).rounded()))").font(RKFont.mono(11, weight: .semibold)).foregroundStyle(domain)
            }
            HStack(spacing: 5) {
                Circle().fill(RKColor.textTertiary).frame(width: 6, height: 6)
                Text("\(Int((a.ref * 100).rounded()))").font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
            }
            Text(a.label).font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(RKColor.elevated))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(RKColor.border, lineWidth: 1))
        .fixedSize()
    }
}

// MARK: - RKRidge — 脊线图(多天逐时曲线叠排,近=亮、远=暗)

struct RKRidgeDay: Identifiable {
    let id = UUID()
    let label: String
    let values: [Int]    // 逐时(通常 24)
}

/// 脊线图:每天一条平滑曲线沿基线叠排,向上溢出叠进上一行;越新越亮(域色 ramp)。
/// 源真原型 rkRidge。hover 跟手浮出 该日 · HH:00 · 值。days 顺序 old→new。
struct RKRidge: View {
    let days: [RKRidgeDay]
    var domain: Color = RKColor.domTime
    var rowH: CGFloat = 30
    var overlap: CGFloat = 1.9
    private let labelW: CGFloat = 44
    // 顶部留白要容下最上一行曲线向上溢出的 amp(= rowH·overlap > rowH),否则最高峰被卡片顶裁。
    private var padT: CGFloat { rowH * (overlap - 1) + 12 }
    private let padB: CGFloat = 14
    @State private var grow = false
    @State private var hover: (day: Int, hour: Int)? = nil
    @State private var hoverPt: CGPoint = .zero
    @State private var width: CGFloat = 0

    var body: some View {
        let n = max(days.count, 1)
        let maxV = Swift.max(days.flatMap { $0.values }.max() ?? 1, 1)
        let height = padT + CGFloat(days.count) * rowH + padB
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let amp = rowH * overlap
                let w = size.width
                for (di, day) in days.enumerated() {
                    let hours = Swift.max(day.values.count, 2)
                    let baseY = padT + CGFloat(di + 1) * rowH
                    let pts = (0..<hours).map { i -> CGPoint in
                        let v = i < day.values.count ? day.values[i] : 0
                        let x = labelW + CGFloat(i) / CGFloat(hours - 1) * (w - labelW)
                        let y = baseY - CGFloat(Double(v) / Double(maxV)) * amp
                        return CGPoint(x: x, y: y)
                    }
                    let recency = days.count > 1 ? Double(di) / Double(days.count - 1) : 1
                    // 面:域色低透明叠在 panel 底上(近似 mix(panel,dom));线:域色 ramp(近白)。
                    var area = Path(); area.move(to: CGPoint(x: pts[0].x, y: baseY)); area.addLine(to: pts[0])
                    rkAppendSmooth(&area, pts)
                    area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: baseY)); area.closeSubpath()
                    ctx.fill(area, with: .color(domain.opacity(0.10 + recency * 0.28)))
                    var line = Path(); line.move(to: pts[0]); rkAppendSmooth(&line, pts)
                    ctx.stroke(line, with: .color(RKColor.ramp(domain, 0.35 + recency * 0.62)),
                               style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    let isLast = di == days.count - 1
                    ctx.draw(Text(day.label).font(RKFont.mono(10)).foregroundStyle(isLast ? RKColor.textPrimary : RKColor.textTertiary),
                             at: CGPoint(x: 0, y: baseY - 2), anchor: .leading)
                }
            }
            if let hv = hover, days.indices.contains(hv.day), days[hv.day].values.indices.contains(hv.hour) {
                rkReadoutLabel(days[hv.day].values[hv.hour].formatted(.number),
                               coord: "\(days[hv.day].label) \(String(format: "%02d:00", hv.hour))")
                    .position(x: min(max(hoverPt.x, 40), max(width - 40, 40)), y: max(hoverPt.y - 16, 10))
            }
        }
        .frame(height: height)
        .opacity(grow ? 1 : 0)
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w }
        })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                let di = Swift.min(Swift.max(Int((pt.y - padT) / rowH), 0), n - 1)
                guard days.indices.contains(di), width > labelW else { hover = nil; return }
                let cols = Swift.max(days[di].values.count, 1)
                let frac = Double((pt.x - labelW) / (width - labelW))   // 0…1 → hour
                let hr = Swift.min(Swift.max(Int((frac * Double(cols - 1)).rounded()), 0), cols - 1)
                hover = (di, hr)
            case .ended: hover = nil
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.5)) { grow = true } }
    }
}

/// 给已 move 到 pts[0] 的 path 追加 Catmull-Rom 平滑曲线(脊线/雷达共用)。
private func rkAppendSmooth(_ path: inout Path, _ pts: [CGPoint]) {
    guard pts.count > 1 else { return }
    if pts.count == 2 { path.addLine(to: pts[1]); return }
    for i in 0..<(pts.count - 1) {
        let p0 = pts[Swift.max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[Swift.min(i + 2, pts.count - 1)]
        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        path.addCurve(to: p2, control1: c1, control2: c2)
    }
}
