import SwiftUI

/// hover 时浮在图表上的读数小标:数值(Departure peach)+ 可选横轴坐标(SF Mono 灰,
/// 日期 MM/dd 或时间 HH:mm)。elevated 底片便于在图表上辨识。
func rkReadoutLabel(_ value: String, coord: String? = nil) -> some View {
    VStack(spacing: 1) {
        Text(value)
            .font(RKFont.display(13))
            .foregroundStyle(RKColor.amber)
        if let coord {
            Text(coord)
                .font(RKFont.mono(9))
                .foregroundStyle(RKColor.textTertiary)
        }
    }
    .padding(.horizontal, 5)
    .padding(.vertical, 2)
    .background(RoundedRectangle(cornerRadius: 2).fill(RKColor.elevated))
    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(RKColor.border, lineWidth: 1))
    .fixedSize()
}

// MARK: - Bar chart (rects + grow-up, recency-fade or heat-tint, hover readout)

/// 柱状图。`.recency`:flat peach,越新越亮(0.3→1.0);`.heat`:thermal ramp。
/// 载入从底部生长;hover 时高亮该柱并在其上方显示数值。
struct RKBars: View {
    @Environment(\.rkValueAnimation) private var updateAnimation
    enum Tinting { case recency, heat, amberHeat }

    let values: [Int]
    var labels: [String]? = nil       // 轴底标签
    var xLabels: [String]? = nil      // hover 读数里的横轴坐标(MM/dd 或 HH:mm)
    var tinting: Tinting = .recency
    var tint: Color = RKColor.domKeys // .recency 模式的基色(默认 peach;Mouse 滚动用 domScroll 等域色)
    var domain: Color = RKColor.domKeys  // .heat/.amberHeat 模式的热度域色(ramp 上色)
    var height: CGFloat = 140
    /// Hourly focus defaults to the first peak. Only publish slot changes to the header.
    var focusSelection: Binding<Int?>? = nil
    @State private var grow = false
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero   // 光标位置(tooltip 跟手)

    private let gap: CGFloat = 3

    var body: some View {
        let maxV = max(values.max() ?? 1, 1)
        let lastIdx = max(values.count - 1, 1)
        let focus = focusSelection == nil ? nil : (hover ?? values.firstIndex(of: maxV))
        VStack(spacing: 6) {
            GeometryReader { geo in
                let count = max(values.count, 1)
                let bw = (geo.size.width - gap * CGFloat(max(values.count - 1, 0))) / CGFloat(count)
                ZStack(alignment: .bottomLeading) {
                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(values.indices, id: \.self) { i in
                            let frac = CGFloat(values[i]) / CGFloat(maxV)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(focus == nil ? fill(i: i, frac: Double(frac), last: lastIdx) : tint.opacity(focus == i ? 1 : 0.32))
                                .brightness(hover == i ? 0.22 : 0)   // 提亮柱子本身的色相,不强行变黄
                                .frame(height: max(grow ? height * frac : 0, values[i] > 0 ? 2 : 0))
                                .frame(maxWidth: .infinity, alignment: .bottom)
                        }
                    }
                    .animation(updateAnimation, value: values)   // 数据变 → 每根柱从旧高升/降到新高(不收空)
                    if let h = hover, values.indices.contains(h), values[h] > 0 || focusSelection != nil {
                        rkReadoutLabel(values[h].formatted(.number), coord: coord(h))
                            .position(x: min(max(hoverPt.x, 26), geo.size.width - 26),
                                      y: max(hoverPt.y - 18, 12))
                    }
                }
                .frame(height: height, alignment: .bottom)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        guard !values.isEmpty else { return }
                        hover = min(max(Int(p.x / max(bw + gap, 1)), 0), values.count - 1)
                        hoverPt = p
                    case .ended: hover = nil
                    }
                }
            }
            .frame(height: height)
            .onChange(of: hover) { _, slot in focusSelection?.wrappedValue = slot }
            if let labels {
                HStack(spacing: gap) {
                    ForEach(labels.indices, id: \.self) { i in
                        Text(labels[i]).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
                            .frame(maxWidth: .infinity).lineLimit(1)
                    }
                }
            }
        }
        .onAppear { withAnimation(RKMotion.grow) { grow = true } }
    }

    private func fill(i: Int, frac: Double, last: Int) -> Color {
        switch tinting {
        case .heat, .amberHeat: return RKColor.ramp(domain, frac)   // 域色明度梯度(双轨制:不再多色温标)
        case .recency:          return tint.opacity(0.3 + 0.7 * Double(i) / Double(last))
        }
    }

    private func coord(_ i: Int) -> String? {
        guard let xLabels, xLabels.indices.contains(i) else { return nil }
        return xLabels[i]
    }
}

// MARK: - Area + line chart (gradient, draw-in, hover crosshair)

/// 速度面积图:peach 渐变面积 + 线左→右描入。hover 时竖线 + 点 + 数值。
struct RKArea: View {
    let values: [Double]
    var xLabels: [String]? = nil
    var height: CGFloat = 180
    @State private var grow = false
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero

    var body: some View {
        let maxV = max(values.max() ?? 1, 1)
        GeometryReader { geo in
            let pts = points(in: geo.size, maxV: maxV)
            let stepX = geo.size.width / CGFloat(max(values.count - 1, 1))
            ZStack {
                RKAreaShape(points: pts, bottomY: geo.size.height)
                    .fill(LinearGradient(colors: [RKColor.amber.opacity(0.30), RKColor.amber.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(grow ? 1 : 0)
                RKLineShape(points: pts)
                    .trim(from: 0, to: grow ? 1 : 0)
                    .stroke(LinearGradient(colors: [RKColor.amber.opacity(0.5), RKColor.amber, RKColor.amberBright],
                                           startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                if let h = hover, pts.indices.contains(h), values[h] > 0 {
                    Rectangle().fill(RKColor.border).frame(width: 1, height: geo.size.height)
                        .position(x: pts[h].x, y: geo.size.height / 2)
                    Circle().fill(RKColor.amber).frame(width: 6, height: 6).position(pts[h])
                    rkReadoutLabel(values[h].formatted(.number.precision(.fractionLength(0))),
                                   coord: (xLabels?.indices.contains(h) ?? false) ? xLabels?[h] : nil)
                        .position(x: min(max(hoverPt.x, 26), geo.size.width - 26), y: max(hoverPt.y - 18, 12))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = min(max(Int((p.x / max(stepX, 1)).rounded()), 0), values.count - 1); hoverPt = p
                case .ended: hover = nil
                }
            }
        }
        .frame(height: height)
        .onAppear { withAnimation(RKMotion.draw) { grow = true } }
    }

    private func points(in size: CGSize, maxV: Double) -> [CGPoint] {
        guard values.count > 1 else { return values.isEmpty ? [] : [CGPoint(x: 0, y: size.height)] }
        let stepX = size.width / CGFloat(values.count - 1)
        let usableH = size.height - 8
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * stepX, y: size.height - CGFloat(v / maxV) * usableH - 4)
        }
    }
}

// MARK: - Time axis and per-app volume

struct RKActivityAxis: View {
    let start: Date
    let end: Date
    let clock: (Date) -> String

    var body: some View {
        let span = end.timeIntervalSince(start)
        let steps = span >= 3600 ? 4 : 1
        HStack(spacing: 0) {
            Text(clock(start))
            if span >= 60 {
                ForEach(1..<steps, id: \.self) { i in
                    Spacer()
                    Text(clock(start.addingTimeInterval(span * Double(i) / Double(steps))))
                }
                Spacer()
                Text(clock(end))
            }
        }
        .font(RKFont.mono(10))
        .foregroundStyle(RKColor.textTertiary)
    }
}

struct RKAppActivityBars: View {
    let buckets: [AppTimelineBucket]
    let names: [String]
    let colors: [Color]
    let clock: (Date) -> String
    @Binding var hovered: Int?
    @State private var selected: Int?
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // The query fills every empty interval. For a single bucket use its default ten-minute span.
    private var interval: TimeInterval {
        buckets.count > 1 ? buckets[1].start.timeIntervalSince(buckets[0].start) : 600
    }

    var body: some View {
        let maxV = CGFloat(max(1, buckets.lazy.map(\.total).max() ?? 1))
        VStack(spacing: 8) {
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(1, buckets.count))
                let unit = geo.size.height / maxV
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let width = min(42, step - min(3, step * 0.18))
                        for (i, bucket) in buckets.enumerated() {
                            let x = (CGFloat(i) + 0.5) * step
                            if selected == i {
                                let highlight = CGRect(x: x - step / 2, y: 0, width: step, height: size.height)
                                context.fill(Path(highlight), with: .color(RKColor.textPrimary.opacity(0.08)))
                            }
                            var y = size.height
                            for (k, count) in bucket.segments.enumerated() where count > 0 {
                                let h = CGFloat(count) * unit
                                y -= h
                                let rect = CGRect(x: x - width / 2, y: y, width: width, height: h - min(1, h * 0.1))
                                let color = colors[k].opacity(hovered == nil || hovered == k ? 1 : 0.35)
                                context.fill(Path(roundedRect: rect, cornerRadius: min(1.5, h / 3)), with: .color(color))
                            }
                        }
                    }
                    .scaleEffect(y: appeared ? 1 : 0, anchor: .bottom)
                    if let selected, buckets.indices.contains(selected) {
                        let center = (CGFloat(selected) + 0.5) * step
                        tooltip(buckets[selected])
                            .position(x: center + (center < geo.size.width / 2 ? 108 : -108),
                                      y: geo.size.height / 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case .active(let p) = phase, step > 0, !buckets.isEmpty else {
                        selected = nil
                        hovered = nil
                        return
                    }
                    let i = min(max(Int(p.x / step), 0), buckets.count - 1)
                    selected = i
                    let level = geo.size.height - p.y
                    var top: CGFloat = 0
                    hovered = buckets[i].segments.indices.first { k in
                        let h = CGFloat(buckets[i].segments[k]) * unit
                        top += h
                        return h > 0 && level <= top
                    }
                }
            }
            .frame(height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("ACTIVITY BY APP"))
            .accessibilityValue(Text(selected.flatMap { buckets.indices.contains($0) ? details(buckets[$0]) : nil } ?? ""))
            .accessibilityAdjustableAction { direction in
                guard !buckets.isEmpty else { return }
                if direction == .increment {
                    selected = min(buckets.count - 1, (selected ?? -1) + 1)
                } else {
                    selected = max(0, (selected ?? buckets.count) - 1)
                }
            }
            if let first = buckets.first, let last = buckets.last {
                RKActivityAxis(start: first.start, end: last.start.addingTimeInterval(interval), clock: clock)
            }
        }
        .onAppear { withAnimation(reduceMotion ? nil : RKMotion.grow) { appeared = true } }
    }

    private func timeRange(_ bucket: AppTimelineBucket) -> String {
        "\(clock(bucket.start)) – \(clock(bucket.start.addingTimeInterval(interval)))"
    }

    private func details(_ bucket: AppTimelineBucket) -> String {
        let values = zip(names, bucket.segments).map { "\($0.0) \($0.1)" }
        return ([timeRange(bucket)] + values + [String(localized: "\(bucket.total.formatted(.number)) keystrokes")]).joined(separator: ", ")
    }

    private func tooltip(_ bucket: AppTimelineBucket) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(timeRange(bucket)).foregroundStyle(RKColor.textSecondary)
            ForEach(names.indices, id: \.self) { k in
                HStack {
                    RoundedRectangle(cornerRadius: 2).fill(colors[k]).frame(width: 8, height: 8)
                    Text(names[k]).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(bucket.segments[k].formatted(.number)).fixedSize()
                }
            }
            HStack {
                Text("Total")
                Spacer()
                Text(bucket.total.formatted(.number))
            }.fontWeight(.semibold)
        }
        .font(RKFont.mono(11))
        .foregroundStyle(RKColor.textPrimary)
        .padding(10)
        .frame(width: 190)
        .background(RKColor.elevated, in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Line sparkline (tiny, draw-in, hover readout) — for LIFETIME card

struct RKLineSparkline: View {
    let values: [Int]
    var xLabels: [String]? = nil
    var height: CGFloat = 32
    @State private var grow = false
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero

    var body: some View {
        let maxV = Double(max(values.max() ?? 1, 1))
        GeometryReader { geo in
            let pts = points(in: geo.size, maxV: maxV)
            let stepX = geo.size.width / CGFloat(max(values.count - 1, 1))
            ZStack {
                RKAreaShape(points: pts, bottomY: geo.size.height)
                    .fill(LinearGradient(colors: [RKColor.amber.opacity(0.18), RKColor.amber.opacity(0.01)],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(grow ? 1 : 0)
                RKLineShape(points: pts)
                    .trim(from: 0, to: grow ? 1 : 0)
                    .stroke(RKColor.amber, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                if let h = hover, pts.indices.contains(h), values[h] > 0 {
                    Circle().fill(RKColor.amber).frame(width: 5, height: 5).position(pts[h])
                    rkReadoutLabel(values[h].formatted(.number),
                                   coord: (xLabels?.indices.contains(h) ?? false) ? xLabels?[h] : nil)
                        .position(x: min(max(hoverPt.x, 26), geo.size.width - 26), y: max(hoverPt.y - 16, 10))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = min(max(Int((p.x / max(stepX, 1)).rounded()), 0), values.count - 1); hoverPt = p
                case .ended: hover = nil
                }
            }
        }
        .frame(height: height)
        .onAppear { withAnimation(RKMotion.draw) { grow = true } }
    }

    private func points(in size: CGSize, maxV: Double) -> [CGPoint] {
        guard values.count > 1 else { return values.isEmpty ? [] : [CGPoint(x: 0, y: size.height / 2)] }
        let stepX = size.width / CGFloat(values.count - 1)
        let usableH = size.height - 4
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * stepX, y: size.height - CGFloat(Double(v) / Double(maxV)) * usableH - 2)
        }
    }
}

// MARK: - Shapes

/// 把折线点用 Catmull-Rom → 三次贝塞尔平滑成曲线,追加到已经 move 到 pts[0] 的 path 上。
/// 控制点取相邻点差的 1/6,曲线穿过每个数据点、段间平滑过渡(无尖角)。
private func appendSmoothCurve(_ path: inout Path, _ pts: [CGPoint]) {
    guard pts.count > 1 else { return }
    if pts.count == 2 { path.addLine(to: pts[1]); return }
    for i in 0..<(pts.count - 1) {
        let p0 = pts[max(i - 1, 0)]
        let p1 = pts[i]
        let p2 = pts[i + 1]
        let p3 = pts[min(i + 2, pts.count - 1)]
        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        path.addCurve(to: p2, control1: c1, control2: c2)
    }
}

private struct RKLineShape: Shape {
    let points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        appendSmoothCurve(&p, points)
        return p
    }
}

private struct RKAreaShape: Shape {
    let points: [CGPoint]
    let bottomY: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let first = points.first, let last = points.last else { return p }
        p.move(to: CGPoint(x: first.x, y: bottomY))
        p.addLine(to: first)
        appendSmoothCurve(&p, points)
        p.addLine(to: CGPoint(x: last.x, y: bottomY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Progress bar (gradient, grow-right)

struct RKProgressBar: View {
    let value: Double
    /// 填充域色(数据身份)。默认击键 domKeys;live 状态只体现在旁边的灯,**不再把进度条染绿**。
    var domain: Color = RKColor.domKeys
    /// 实际绘制的填充比例 —— 由 `RKMotion.grow` 曲线动画驱动:初次加载从 0 生长、值变化(切 range/
    /// 日期)生长到新值。clamp [0,1] 防末尾过冲(曲线 y2>1)把填充顶出轨道外。
    @State private var shown: Double = 0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(RKColor.well)   // 轨道用凹陷井底
                RoundedRectangle(cornerRadius: 3)
                    .fill(gradient)
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, shown))))
            }
        }
        .frame(height: 6)
        .onAppear { withAnimation(RKMotion.grow) { shown = value } }
        .onChange(of: value) { withAnimation(RKMotion.grow) { shown = value } }
    }

    /// 域色明度渐变:域色暗端 → 域色 → 近白热。用 ramp 取两端,任何域色一致。
    private var gradient: LinearGradient {
        LinearGradient(colors: [RKColor.ramp(domain, 0.35), domain, RKColor.ramp(domain, 0.92)],
                       startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - KPM over time (dual-track)

/// The chart supplies chronological samples and nonempty, disjoint burst segments.
enum KPMHoverLookup {
    private static func lowerBound(count: Int, before: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if before(middle) {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    static func nearestPoint(in points: [CGPoint], at x: CGFloat) -> Int? {
        guard !points.isEmpty else { return nil }
        let right = lowerBound(count: points.count) { points[$0].x < x }
        if right == 0 { return 0 }
        if right == points.count { return right - 1 }
        return x - points[right - 1].x <= points[right].x - x ? right - 1 : right
    }

    static func burstValue(in segments: [[CGPoint]], at x: CGFloat) -> Double? {
        let index = lowerBound(count: segments.count) { segments[$0].last!.x < x }
        guard index < segments.count else { return nil }
        let points = segments[index]
        guard x >= points[0].x else { return nil }
        let right = lowerBound(count: points.count) { points[$0].x < x }
        guard right > 0 else { return Double(points[0].y) }
        let a = points[right - 1], b = points[right]
        let fraction = (x - a.x) / (b.x - a.x)
        return Double(a.y) + Double(fraction) * Double(b.y - a.y)
    }
}

/// 双轨「KPM 随时间」：实线+面积 = 平滑持续速度(keys/min)；虚线 = liveCaliber EMA 爆发轨(断空段)；
/// 金色竖直 guide = 当日 Peak(顶部标记，**不钉在任何线上**，规避"悬浮点")。
/// x 轴按时间归一化 [0,1]，两轨共用同一 y 标度 maxV。
struct RKKPMActivity: View {
    let day: Date
    let sustained: [CGPoint]        // x∈[0,1](线性时间轴,首→末活跃), y = keys/min
    let sustainedTimes: [Date]      // 与 sustained 平行：每点真实时刻(tooltip 用)
    let burstSegments: [[CGPoint]]  // x∈[0,1](同一线性映射), y = kpm; 已断空段
    let peakKPM: Int
    let peakX: Double?              // 峰值在 x 上的位置；nil = 无峰
    var domain: Color = RKColor.domKeys
    var height: CGFloat = 200
    var clockFormatter: ((Date) -> String)? = nil

    @State private var grow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let hhmm: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    private var maxV: Double {
        let sMax = sustained.lazy.map(\.y).max() ?? 0
        let bMax = burstSegments.lazy.compactMap { $0.lazy.map(\.y).max() }.max() ?? 0
        return max(sMax, bMax, Double(peakKPM), 1)
    }

    var body: some View {
        let mv = maxV
        let curve = KPMCurveVector(points: sustained, times: sustainedTimes, maxV: mv)
        let grid = KPMCurveGrid(day: day, times: sustainedTimes)
        return GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                KPMSustainedLayer(curve: curve, size: geo.size, domain: domain, revealed: grow || reduceMotion)
                    .animation(grid != nil && !reduceMotion ? RKMotion.curveMorph : nil, value: curve)
                    .id(grid)
                    .id(reduceMotion)
                    .transition(.identity)
                ForEach(Array(burstSegments.enumerated()), id: \.offset) { _, seg in
                    BurstSegShape(points: seg, maxV: mv)
                        .trim(from: 0, to: grow || reduceMotion ? 1 : 0)
                        .stroke(RKColor.textSecondary.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round, dash: [3, 3]))
                }
                .animation(reduceMotion ? nil : RKMotion.draw, value: grow)
                .id(reduceMotion)
                if let pf = peakX {
                    let px = CGFloat(pf) * w
                    Rectangle().fill(RKColor.achGold.opacity(0.55)).frame(width: 1, height: h)
                        .position(x: px, y: h / 2)
                    Circle().fill(RKColor.achGold).frame(width: 6, height: 6).position(x: px, y: 3)
                }
            }
            // Flatten the dense strokes together; the pointer readout updates above this layer.
            .drawingGroup()
            .allowsHitTesting(false)
            .overlay {
                KPMHoverLayer { cursor in
                    if let i = KPMHoverLookup.nearestPoint(in: sustained, at: cursor.x / max(w, 1)) {
                        let point = sustained[i]
                        let x = point.x * w
                        let bv = KPMHoverLookup.burstValue(in: burstSegments, at: point.x)
                        Rectangle().fill(RKColor.border).frame(width: 1, height: h)
                            .position(x: x, y: h / 2)
                        Circle().fill(domain).frame(width: 6, height: 6)
                            .position(x: x, y: yPixel(point.y, h: h, mv: mv))
                        if let bv {
                            Circle().strokeBorder(RKColor.textSecondary, lineWidth: 1.5).frame(width: 7, height: 7)
                                .position(x: x, y: yPixel(bv, h: h, mv: mv))
                        }
                        kpmTooltip(time: timeLabel(i), sustained: Int(point.y.rounded()),
                                   burst: bv.map { Int($0.rounded()) })
                            .position(x: min(max(cursor.x, 46), w - 46), y: max(cursor.y - 26, 18))
                    }
                }
            }
        }
        .frame(height: height)
        .onAppear {
            guard !grow else { return }
            withAnimation(reduceMotion ? nil : RKMotion.curveDraw) { grow = true }
        }
    }

    private func timeLabel(_ i: Int) -> String {
        guard i >= 0, i < sustainedTimes.count else { return "" }
        return clockFormatter?(sustainedTimes[i]) ?? Self.hhmm.string(from: sustainedTimes[i])
    }

    /// kpm 值 → 像素 y(与实线和虚线同标度)。
    private func yPixel(_ v: Double, h: CGFloat, mv: Double) -> CGFloat {
        h - CGFloat(v / mv) * (h - 8) - 4
    }

    /// hover 双值读数:时刻 + 实线(rate)值 + 虚线(burst)值,各带线型色标,避免只显示一条造成误读。
    private func kpmTooltip(time: String, sustained: Int, burst: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(time).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
            HStack(spacing: 5) {
                Capsule().fill(domain).frame(width: 12, height: 2)
                Text("\(sustained)").font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary)
                Text("rate").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
            }
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    Capsule().fill(RKColor.textSecondary).frame(width: 4, height: 2)
                    Capsule().fill(RKColor.textSecondary).frame(width: 4, height: 2)
                }.frame(width: 12, alignment: .leading)
                Text(burst.map(String.init) ?? "—").font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary)
                Text("burst").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 3).fill(RKColor.elevated))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(RKColor.border, lineWidth: 1))
        .fixedSize()
    }
}

/// A live chart can extend its time axis. Only morph within the same day's
/// uninterrupted sampling grid. Downsampling can leave a shorter final step.
struct KPMCurveGrid: Hashable {
    let day: Date
    let start: Date
    let step: TimeInterval

    init?(day: Date, times: [Date]) {
        guard let first = times.first else { return nil }
        self.day = day
        start = first
        step = times.count > 1 ? times[1].timeIntervalSince(first) : EventAggregator.bucketSeconds
        guard step > 0 else { return nil }
        for i in times.indices.dropFirst() {
            let interval = times[i].timeIntervalSince(times[i - 1])
            guard interval == step || (i == times.count - 1 && interval > 0 && interval < step)
            else { return nil }
        }
    }
}

/// Store displacements under real timestamps. A new sample starts at the
/// previous endpoint (zero displacement). A dropped downsample endpoint shrinks
/// back to its predecessor. Shared timestamps keep their identity on every frame.
struct KPMCurveVector: VectorArithmetic {
    private typealias Step = AnimatablePair<CGFloat, CGFloat>
    private var steps: [Date: Step] = [:]
    static let zero = KPMCurveVector()

    private init() {}

    init(points: [CGPoint], times: [Date], maxV: Double) {
        var previous = Step.zero
        for (point, time) in zip(points, times) {
            let position = Step(point.x, point.y / maxV)
            steps[time] = position - previous
            previous = position
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        // Keep zero knots for drawing (the first sample can sit at the origin).
        // For vector arithmetic, a missing timestamp has zero displacement.
        lhs.steps.allSatisfy { $0.value == (rhs.steps[$0.key] ?? .zero) }
            && rhs.steps.allSatisfy { $0.value == (lhs.steps[$0.key] ?? .zero) }
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        var result = lhs
        result.steps.merge(rhs.steps, uniquingKeysWith: +)
        return result
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        var result = lhs
        for (time, step) in rhs.steps { result.steps[time, default: .zero] -= step }
        return result
    }

    mutating func scale(by rhs: Double) {
        for key in steps.keys { steps[key]?.scale(by: rhs) }
    }

    var magnitudeSquared: Double { steps.values.reduce(0) { $0 + $1.magnitudeSquared } }

    func points(in size: CGSize) -> [CGPoint] {
        var position = Step.zero
        var result: [CGPoint] = []
        result.reserveCapacity(steps.count)
        for time in steps.keys.sorted() {
            position += steps[time]!
            let x = min(max(position.first, 0), 1) * size.width
            // The spring can briefly retract an inserted knot past its neighbor.
            // Keep the rendered time axis monotonic and discard collapsed knots.
            if let last = result.last, x <= last.x { continue }
            result.append(CGPoint(x: x, y: size.height - position.second * (size.height - 8) - 4))
        }
        return result
    }
}

private struct KPMSustainedLayer: View, Animatable {
    var curve: KPMCurveVector
    let size: CGSize
    let domain: Color
    let revealed: Bool

    var animatableData: KPMCurveVector {
        get { curve }
        set { curve = newValue }
    }

    var body: some View {
        let points = curve.points(in: size)
        ZStack {
            RKAreaShape(points: points, bottomY: size.height)
                .fill(LinearGradient(colors: [domain.opacity(0.42), domain.opacity(0.01)],
                                     startPoint: .top, endPoint: .bottom))
                .opacity(revealed ? 1 : 0)
            RKLineShape(points: points)
                .trim(from: 0, to: revealed ? 1 : 0)
                .stroke(domain, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct KPMHoverLayer<Content: View>: View {
    @ViewBuilder var readout: (CGPoint) -> Content
    @State private var cursor: CGPoint?

    var body: some View {
        ZStack {
            Color.clear
            if let cursor { readout(cursor) }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): cursor = point
            case .ended: cursor = nil
            }
        }
        .transaction { $0.animation = nil }
    }
}

/// 虚线爆发轨单段 Shape：点 x∈[0,1] 归一化时间、y=kpm，按容器 rect 映射(与 sustained 同标度)。
private struct BurstSegShape: Shape {
    let points: [CGPoint]   // x∈[0,1], y=kpm
    let maxV: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let usableH = rect.height - 8
        let mapped = points.map { pt in
            CGPoint(x: pt.x * rect.width, y: rect.height - CGFloat(Double(pt.y) / maxV) * usableH - 4)
        }
        guard let first = mapped.first else { return p }
        p.move(to: first)
        appendSmoothCurve(&p, mapped)
        return p
    }
}
