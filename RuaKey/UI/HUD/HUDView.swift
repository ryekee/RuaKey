import SwiftUI
import Combine
import AppKit

/// 浮动 HUD —— 三种布局(由 app.hudLayout 切换):横排 Strip / 竖排 Column / 单 KPM Mini。
/// 外观走设计系统 v3.1(源真 design/ruakey_design_remaster/hud):面板 r-14 + well 半透底 +
/// --line 描边 + 顶部内高光;**所有击键数据
/// (KPM/键帽/里程)走 A 轨 peach(domKeys)**,峰值/记录走金(ach-gold)。
/// Strip/Column 共用以下模块(顺序由 hudModuleOrder),横排时三块横排:
///  1. Live KPM —— 赛车转速表风:**最左一根竖向速度条**(暗 peach→peach→近白热,按高度
///     定色、从底部充到当前 KPM),金横标线指今日峰值;右侧上下摆放实时 KPM 大数(peach 数字轮)
///     与峰值(◆ icon + 数字,金)。破纪录时峰值金辉脉冲。超过 999 用 "1.1k" 紧凑显示。
///  2. Live key —— 最近一次按键落在机械键帽上;固定槽宽(按「Right ⌘」预留),短键居中。
///  3. Today —— 今日总数走老式里程表,固定 5 位数字轮(零补),超 99999 改 "10.92k"。
struct HUDView: View {
    var usesExternalChrome = false
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow

    private var live: Bool { app.isKeyboardListening }

    /// 点击 HUD → 呼出主窗口(与菜单栏「Open RuaKey」同一套)。
    /// ⚠️ 鼠标悬停让路(`hudDodgeCursor`,默认开)开着时,光标靠近 HUD 会先躲开 → 点不到;
    /// 要可靠点击需在设置关掉它。
    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Today 里程表「动画驱动值」—— 不直接绑 liveTodayTotal(逐键变化会让滚动动画互相打断
    /// → 卡顿)。改由按需 0.18s 节流驱动:无输入或隐藏时 0 唤醒,打字时每次离散跳变都能播完动画。
    @State private var displayTotal = 0
    @State private var lastRollTime: TimeInterval = 0
    @State private var pendingRollTask: Task<Void, Never>?

    /// 面板圆角(源真,v3.1 = 15)——**必须与 `HUDController.roundedMask(radius:)` 一致**,否则
    /// behind-window 模糊层裁不到、白底窗口下边角漏方。
    static let cornerRadius: CGFloat = 15
    /// 面板外的透明外边距 —— 给按键方位光影(`HUDEdgeGlow`)向**窗外**晕开留画布。
    /// **必须与 `HUDController` 里模糊层的 inset 一致**,否则 behind-window 模糊会盖满外边距、
    /// 面板看起来凭空大一圈。
    static let glowMargin: CGFloat = 12

    var body: some View {
        // 三布局共用统一面板 chrome(v3.1):well 半透底(透出背后被模糊的桌面)、r-14 圆角、
        // --line 描边 + 顶部 1px 内高光(对齐 Soft Elevated 卡)。整块可点呼出主窗。
        // 背景模糊由 HUDController 的 NSVisualEffectView 提供;无投影(hasShadow=false,
        // 系统投影会沿边缘光影的外缘描出一圈"气泡"轮廓,见 HUDController 注释)。
        let r = Self.cornerRadius
        return layoutBody
            .background(RKColor.well.opacity(usesExternalChrome ? 0 : 0.66))
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(   // --line 面板描边
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .strokeBorder(usesExternalChrome ? .clear : RKColor.border, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .overlay(   // 顶部 1px 内高光(Soft Elevated 同款,中性、从顶边向下淡出)
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [usesExternalChrome ? .clear : RKColor.insetHi, .clear],
                                                 startPoint: .top, endPoint: .center),
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .overlay {   // 按键方位光影:与面板同 frame(overlay 不吃前面的 clipShape),向外晕进 glowMargin
                HUDEdgeGlow(tick: app.liveKeyTick, keyX: app.liveKeyX,
                            live: live, active: app.hudActive)
            }
            .contentShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .onTapGesture { openMain() }
            // 只有 Mini 的非补零数字会随 KPM 变宽(Strip/Column 宽度固定:keyBlock 预留最大宽、
            // 里程表定宽),别的布局不必每次 KPM 变化都 layoutSubtree+重设窗口尺寸。
            .onChange(of: app.liveKPM) { old, new in
                // 只有 Mini 的非补零数字会随**位数/紧凑格式**变宽,才需要重设窗口尺寸;同位数宽度不变
                // (Departure Mono 等宽),别每次 KPM(最高 2Hz)都 layoutSubtree+setContentSize。
                // Strip/Column 宽度本就固定(keyBlock 预留最大宽、里程表定宽),不在此列。
                guard app.hudActive, app.hudController?.isShowingBrief != true, app.hudLayout == .mini else { return }
                if compact(old).count != compact(new).count { app.repositionHUD() }
            }
            .padding(Self.glowMargin)   // 透明外边距:光影的窗外画布(模糊层在 Controller 里同步内缩)
    }

    /// 按 hudLayout 分发(各 body 自带内距)。
    @ViewBuilder
    private var layoutBody: some View {
        switch app.hudLayout {
        case .strip:  stripBody
        case .column: columnBody
        case .mini:   miniBody
        }
    }

    /// 横排(现状):模块从左到右,竖分隔线。
    private var stripBody: some View {
        let mods = app.hudVisibleModules
        return HStack(alignment: .center, spacing: 0) {
            ForEach(Array(mods.enumerated()), id: \.element) { idx, m in
                if idx > 0 { divider }
                block(for: m)
            }
        }
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 14)
    }

    /// 竖排:同一份模块上下堆叠、横分隔线、整列居中。列宽 = 最宽模块(VStack 默认取最宽子视图)。
    private var columnBody: some View {
        let mods = app.hudVisibleModules
        return VStack(alignment: .center, spacing: 14) {   // 竖向留空,模块/分隔线不再相贴(sp 邻档)
            ForEach(Array(mods.enumerated()), id: \.element) { idx, m in
                if idx > 0 { hDivider }
                block(for: m)
            }
        }
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 16)   // sp-4
    }

    /// Mini:单个 Live KPM 大数药丸(只数字、无 "KPM" 字),随速度变色,非监听灰显。源真网页伴侣 demo。
    private var miniBody: some View {
        let kpm = live ? app.liveKPM : 0
        let peak = app.hudPeakKPM
        let scale = Double(max(peak, kpm, 60)) * 1.15
        let fillFrac = min(1, Double(kpm) / scale)
        let speedColor = RKColor.ramp(RKColor.domKeys, fillFrac)   // 击键数据 → A 轨 peach 明度梯度
        return Text(compact(kpm))
            .font(RKFont.display(26))
            .foregroundStyle(live ? RKColor.domKeys : RKColor.stIdle)
            .contentTransition(.numericText(value: Double(kpm)))
            .animation(.easeOut(duration: 0.2), value: kpm)
            // shadow 放在 animation(value: kpm) **之后**:否则 speedColor 随 kpm 变化被逐帧插值,
            // shadow color 是 CAFilter 参数,每 2Hz 更新就触发一段 0.2s 的 per-frame filter 重造。
            // 下移后颜色随 2Hz 直接跳变(EMA 已平滑速度、数字本身也是跳变),filter 每次只重造一次。
            .shadow(color: live ? speedColor.opacity(0.9) : .clear, radius: 4)
            .fixedSize()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
    }

    /// 竖排模块间的横分隔线(定宽居中;窄于多数模块,模块更宽时由 VStack 撑开整列宽)。
    private var hDivider: some View {
        Rectangle().fill(RKColor.border).frame(width: 58, height: 1)
    }

    /// 按模块类型渲染对应块（顺序/显隐由 hudVisibleModules 决定）。
    @ViewBuilder
    private func block(for m: HUDModule) -> some View {
        switch m {   // Strip 模块横距统一 14(sp 邻档);Column 由 hPad 压到 4
        case .kpm:       kpmBlock.padding(.horizontal, hPad(14))
        case .activeKey: keyBlock.padding(.horizontal, hPad(14))
        case .funny:     FunnyBlock().padding(.horizontal, hPad(14))
        case .odometer:  todayBlock.padding(.horizontal, hPad(14))
        }
    }

    /// 模块横向内距:横排保留原值(维持横排左右分隔节奏);竖排压到极小
    /// —— 竖排靠纵向堆叠 + 横分隔线分隔,模块自带的横向 padding 是多余宽度。
    private func hPad(_ strip: CGFloat) -> CGFloat {
        app.hudLayout == .column ? 4 : strip
    }

    private var divider: some View {
        Rectangle().fill(RKColor.border).frame(width: 1, height: 50)
    }

    // MARK: - Block 1 · Live KPM (vertical tachometer + peak bar)

    /// 速度条 / 右侧读数列共享高度 —— PEAK 顶、实时值底,与峰值标线对齐。
    private static let kpmH: CGFloat = 56

    private var kpmBlock: some View {
        let kpm = live ? app.liveKPM : 0
        let peak = app.hudPeakKPM            // 恒为今天的 peak,不随主窗口切日期
        let scale = Double(max(peak, kpm, 60)) * 1.15
        let fillFrac = min(1, Double(kpm) / scale)
        let peakFrac = min(1, Double(peak) / scale)
        let record = live && kpm > 0 && kpm >= peak && peak > 0
        let speedColor = RKColor.ramp(RKColor.domKeys, fillFrac)            // 当前速度对应的 peach 色阶 —— 给读数光影
        return Group {
            if app.hudLayout == .column {
                // 竖排:追求**窄** —— PEAK 顶 / 实时值轮底 的紧凑竖列,不把 PEAK 横向铺到速度条左侧
                // (那会加宽整列)、也不追求与他模块对齐(竖排模块是上下堆叠,没有"最右轮"要对齐)。
                HStack(alignment: .center, spacing: 12) {
                    gauge(fill: fillFrac, peak: peakFrac)
                    VStack(alignment: .leading, spacing: 0) {
                        PeakReadout(peak: peak, record: record)   // PEAK 顶
                        Spacer(minLength: 4)
                        kpmReadout(kpm, glow: speedColor)         // 实时值轮 底
                    }
                    .frame(height: Self.kpmH)
                    .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                // 横排:实时值轮垂直居中(与最右总键数轮对齐);PEAK 顺时针 90° 竖排贴速度条左侧。
                // ◆ 落顶(贴近金峰线,近顶):先定 46×16 横排 footprint(左对齐),旋转后交换成 16×46 视觉盒,
                // ◆ 稳定落顶、不随位数漂移;.center 让 46 高盒在 56 速度条内居中,◆ 正好齐金峰线。
                HStack(alignment: .center, spacing: 12) {        // 速度条 ↔ 实时值轮 = sp-3
                    HStack(alignment: .center, spacing: 4) {     // PEAK ↔ 速度条 = sp-1(规范最小间距,紧贴)
                        PeakReadout(peak: peak, record: record)
                            .frame(width: 46, height: 16, alignment: .leading)
                            .rotationEffect(.degrees(90))
                            .frame(width: 16, height: 46)
                        gauge(fill: fillFrac, peak: peakFrac)
                    }
                    kpmReadout(kpm, glow: speedColor)
                }
            }
        }
    }

    /// ≤999 原样;否则 "1.1k" 紧凑显示,保证读数区不被截断。
    private func compact(_ v: Int) -> String {
        v < 1000 ? "\(v)" : String(format: "%.1fk", Double(v) / 1000)
    }

    /// Live KPM 走数字轮 —— 跟右边 odometer 同款滚动观感(peach、最少 3 位、零补;≥1000 自然展开 4 位)。
    /// `glow` = 当前速度对应的 peach 色阶色,做字符光影(暗 peach → peach → 近白热随速度变)。
    private func kpmReadout(_ value: Int, glow: Color) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(String(format: "%03d", value).enumerated()), id: \.offset) { _, ch in
                kpmReel(ch, value: value, glow: glow)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(RKColor.well))
        .animation(.easeOut(duration: 0.12), value: value)   // 驱动数字轮滚动(EMA 已平滑,缓动只去锯齿)
    }

    /// 单个 KPM 数字轮(绿色版 reel)。KPM 有升有降,按值决定上下滚向。光影色随速度(`glow`)走。
    private func kpmReel(_ ch: Character, value: Int, glow: Color) -> some View {
        Text(String(ch))
            .font(RKFont.display(22))
            .foregroundStyle(live ? RKColor.domKeys : RKColor.stIdle)
            .shadow(color: live ? glow.opacity(0.95) : .clear, radius: 3)   // 内层:紧实亮芯
            .shadow(color: live ? glow.opacity(0.7) : .clear, radius: 8)    // 外层:扩散晕染
            // 去掉 .animation(value: glow):glow 是速度色阶,原来每 2Hz 更新都跑一段 0.25s 的
            // per-frame shadow-color 插值(CAFilter 参数,×2 层逐帧重造)。让它随 2Hz 直接跳变
            // —— EMA 已平滑速度、数字轮也是 2Hz 跳,视觉几乎无差,filter 每次只重造一次。
            .frame(width: 17, height: 30)
            .background(reelFace(corner: 2))
            .overlay(Rectangle().fill(Color.black.opacity(0.42)).frame(height: 1))   // 滚轮接缝中线
            .contentTransition(.numericText(value: Double(value)))
    }

    /// 竖向转速表:单色域色明度梯度(暗 peach 底 → peach → 近白热顶),从底部充到当前 KPM;金横标线指峰值。
    private func gauge(fill: Double, peak: Double) -> some View {
        let ramp = LinearGradient(colors: [RKColor.ramp(RKColor.domKeys, 0.3), RKColor.domKeys, RKColor.ramp(RKColor.domKeys, 0.95)],
                                  startPoint: .bottom, endPoint: .top)
        return GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(RKColor.well)            // 槽底
                RoundedRectangle(cornerRadius: 3).fill(ramp).opacity(0.16)      // 全程色阶(暗显)
                // 当前填充:整条渐变按 fill 高度从底揭开 —— 颜色随高度固定,低速只露暗 peach 底
                RoundedRectangle(cornerRadius: 3).fill(ramp)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .mask(alignment: .bottom) { Rectangle().frame(height: max(0, h * fill)) }
                // 峰值横标(金 = 记录刻度)
                Rectangle().fill(RKColor.achGold)
                    .frame(height: 2)
                    .shadow(color: RKColor.achGold.opacity(0.7), radius: 3)
                    .offset(y: -min(h - 2, h * peak))
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.black.opacity(0.3), lineWidth: 1))  // 槽口内凹边
            .animation(.easeOut(duration: 0.2), value: fill)
            .animation(.easeOut(duration: 0.2), value: peak)
        }
        .frame(width: 10, height: Self.kpmH)
    }

    /// 数字轮金属面:干净渐变(well→panelHover→panelHover→well,中段抬到 #232336)+ 圆柱顶/底压暗受光。
    private func reelFace(corner: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: corner).fill(LinearGradient(
            colors: [RKColor.well, RKColor.panelHover, RKColor.panelHover, RKColor.well],
            startPoint: .top, endPoint: .bottom))
            .overlay(
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.32), location: 0.0),
                    .init(color: .clear,               location: 0.30),
                    .init(color: .clear,               location: 0.70),
                    .init(color: .black.opacity(0.32), location: 1.0)
                ], startPoint: .top, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: corner))
            )
    }

    // MARK: - Block 2 · Live key (framed keycap)

    /// 固定槽:用一个隐藏的「Right ⌘」键帽撑出可能出现的最大宽度,实际键帽叠在上面**居中**
    /// —— 1u 短键也居中,模块宽度恒定不抖。
    private var keyBlock: some View {
        keycap("Right ⌘")
            .hidden()
            .overlay(LiveKeycap(label: live ? app.liveKeyLabel : "—",
                                tick: app.liveKeyTick, live: live))
    }

    /// 静态键帽 —— 仅用作上面的隐藏宽度撑子(LiveKeycap 的视觉度量必须与它一致)。
    private func keycap(_ label: String) -> some View {
        let combo = label.count > 1
        let off = label == "—"
        return Text(label)
            .font(RKFont.mono(combo ? 15 : 18, weight: .semibold))
            .foregroundStyle(off ? RKColor.stIdle : RKColor.domKeys)
            .lineLimit(1)
            .padding(.horizontal, combo ? 10 : 0)
            .frame(minWidth: 42, minHeight: 42)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(RKColor.base)
                    RoundedRectangle(cornerRadius: 4.5)
                        .fill(LinearGradient(colors: [RKColor.elevated, RKColor.panel],
                                             startPoint: .top, endPoint: .bottom))
                        .padding(2)
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(off ? RKColor.border : RKColor.domKeys.opacity(0.55), lineWidth: 1))
    }

    // MARK: - Block 3 · Today (mechanical odometer)

    /// 5 位数字轮的固定内容宽度(轮宽 15 × 5 + 间距 2 × 4)。
    private static let reelsW: CGFloat = 5 * 15 + 4 * 2

    private var todayBlock: some View {
        todayReadout(displayTotal)
            .onAppear { displayTotal = app.hudTodayTotal }
            .onDisappear { pendingRollTask?.cancel(); pendingRollTask = nil }
            .onChange(of: app.hudTodayTotal) { _, target in
                guard app.hudActive, target != displayTotal else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - lastRollTime
                if elapsed >= 0.18 {
                    pendingRollTask?.cancel()
                    pendingRollTask = nil
                    lastRollTime = now
                    withAnimation(.easeOut(duration: 0.16)) { displayTotal = target }
                } else if pendingRollTask == nil {
                    let delayNs = UInt64(max(0.01, 0.18 - elapsed) * 1_000_000_000)
                    pendingRollTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: delayNs)
                        guard !Task.isCancelled else { return }
                        pendingRollTask = nil
                        guard app.hudActive else { return }
                        let latest = app.hudTodayTotal
                        guard latest != displayTotal else { return }
                        lastRollTime = ProcessInfo.processInfo.systemUptime
                        withAnimation(.easeOut(duration: 0.16)) { displayTotal = latest }
                    }
                }
            }
            // 重新可见时一次性追平(隐藏期间不动画,避免一上来狂滚)。
            .onChange(of: app.hudActive) { _, active in
                pendingRollTask?.cancel()
                pendingRollTask = nil
                if active {
                    lastRollTime = ProcessInfo.processInfo.systemUptime
                    displayTotal = app.hudTodayTotal
                }
            }
    }

    /// 今日总数:固定预留 5 位数字轮、零补(987 → 00987);超过 99999 改用 "10.92k" 紧凑式。
    private func todayReadout(_ value: Int) -> some View {
        Group {
            if value <= 99999 {
                HStack(spacing: 2) {
                    ForEach(Array(String(format: "%05d", value).enumerated()), id: \.offset) { _, ch in
                        reel(ch)
                    }
                }
            } else {
                Text(String(format: "%.2fk", Double(value) / 1000))
                    .font(RKFont.display(18))
                    .foregroundStyle(live ? RKColor.domKeys : RKColor.stIdle)
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
        }
        .frame(width: Self.reelsW, alignment: .trailing)
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(RKColor.well))
    }

    /// 单个数字轮 —— 全部同一个颜色(不再单独高亮个位)。滚动动画由节流后的 `displayTotal`
    /// 驱动(见 todayBlock),离散跳变间隔 ≥ 动画时长,不会互相打断 → 有滚动又不卡。
    private func reel(_ ch: Character) -> some View {
        Text(String(ch))
            .font(RKFont.display(18))
            .foregroundStyle(live ? RKColor.domKeys : RKColor.stIdle)
            .frame(width: 15, height: 26)
            .background(reelFace(corner: 2))
            .overlay(   // 滚轮接缝中线
                Rectangle().fill(Color.black.opacity(0.42)).frame(height: 1)
            )
            .contentTransition(.numericText(countsDown: false))
    }
}

/// 实时按键键帽 —— 每次按键(`tick` 变化)都做一次「按下回弹 + 微光」微动,这样**连续敲同一个
/// 键**也看得见触发(标签不变,tick 每击都变)。源真 comp-hud.html 的 `anim-press`/`anim-tick`。
/// 视觉度量必须与 `HUDView.keycap(_:)` 静态撑子一致(同字号/内距/最小尺寸),否则宽度会抖。
private struct LiveKeycap: View {
    let label: String
    let tick: Int
    let live: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 按下深度 0…1(驱动下沉 + 缩放)。
    @State private var press: Double = 0
    /// 微光强度 0…1(驱动字符发光 + 边框提亮)。
    @State private var glow: Double = 0

    private var combo: Bool { label.count > 1 }
    private var off: Bool { label == "—" }

    var body: some View {
        Text(label)
            .font(RKFont.mono(combo ? 15 : 18, weight: .semibold))
            .foregroundStyle(off ? RKColor.stIdle : RKColor.domKeys)
            .shadow(color: RKColor.domKeys.opacity(glow * 0.85), radius: 5)
            .lineLimit(1)
            .padding(.horizontal, combo ? 10 : 0)
            .frame(minWidth: 42, minHeight: 42)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(RKColor.base)
                    RoundedRectangle(cornerRadius: 4.5)
                        .fill(LinearGradient(colors: [RKColor.elevated, RKColor.panel],
                                             startPoint: .top, endPoint: .bottom))
                        .padding(2)
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(off ? RKColor.border
                                  : RKColor.domKeys.opacity(0.55 + glow * 0.45), lineWidth: 1))
            .scaleEffect(1 - press * 0.05, anchor: .center)
            .offset(y: press * 2)
            .onChange(of: tick) { pulse() }
    }

    /// 一次按键微动:快速下沉 + 点亮(50ms),再回弹(160ms)、余辉缓退(420ms)。
    /// 快速连打时 withAnimation 会被下一击打断重启 —— 键帽持续轻颤、微光不灭,正是「热键」观感。
    private func pulse() {
        guard live, !off else { return }
        guard !reduceMotion else { return }   // honor prefers-reduced-motion
        withAnimation(.easeOut(duration: 0.05)) { press = 1; glow = 1 }
        withAnimation(.easeOut(duration: 0.16).delay(0.05)) { press = 0 }
        withAnimation(.easeOut(duration: 0.42).delay(0.05)) { glow = 0 }
    }
}

/// 峰值读数(◆ + 数字)—— 记录域 = 金(ach-gold)。常态 opacity .78;在峰值**正在被刷新**
/// (record)时 opacity 提满,并在 peak **真增长(破纪录)**时点一次 ≤700ms 金辉脉冲后熄。
/// 脉冲触发挂在 **peak 增长**上而非 record:record = `kpm >= peak`,kpm 反复追平已有 peak
/// 会让 record 频繁翻 true、误闪;只有 peak 真涨才是破纪录。脉冲只驱动 glow 状态量、不碰文字
/// 几何(早先 `.animation(.spring, value:)` 包住会变宽的数字 → 宽度跳变被弹簧 animate → 抖动)。
private struct PeakReadout: View {
    let peak: Int
    let record: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse: Double = 0      // 0…1 金辉强度,脉冲后归 0
    @State private var lastPeak: Int = -1     // -1 = 未初始化;首次出现只记基线、不脉冲

    var body: some View {
        HStack(spacing: 4) {
            RKIcon(name: "text.diamond", size: 8, color: RKColor.achGold, kind: .chart)
            Text(compact(peak)).font(RKFont.display(11))
                .contentTransition(.numericText())
        }
        .foregroundStyle(RKColor.achGold)
        .opacity(record ? 1 : 0.78)
        .shadow(color: RKColor.achGold.opacity(pulse * 0.8), radius: pulse * 7)
        .onAppear { lastPeak = peak }
        .onChange(of: peak) { _, newPeak in
            defer { lastPeak = newPeak }
            guard lastPeak >= 0, newPeak > lastPeak, !reduceMotion else { return }   // 仅峰值真增长才点金辉
            pulse = 1
            withAnimation(.easeOut(duration: 0.7)) { pulse = 0 }
        }
    }
    private func compact(_ v: Int) -> String { v < 1000 ? "\(v)" : String(format: "%.1fk", Double(v) / 1000) }
}

/// 按键方位边缘光影 —— 每次按键(`tick` 变化)在面板描边上点亮一段向外晕开的 peach 光,
/// **水平位置跟按键在键盘上的方位走**(`keyX`:A 亮左、P 亮右、空格亮中)。连续敲击时热点
/// 沿边缘滑动,像光标在键盘上游走。击键数据 = A 轨 peach(与键帽/KPM 同域);快速衰减(~0.45s),
/// 不常亮。reduce-motion / 离线 / HUD 隐藏时不触发。
private struct HUDEdgeGlow: View {
    let tick: Int
    let keyX: Double        // 0(左)…1(右)
    let live: Bool
    let active: Bool        // = app.hudActive:隐藏时不做动画
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intensity: Double = 0
    @State private var glowX: Double = 0.5

    var body: some View {
        let r = HUDView.cornerRadius
        let ring = RoundedRectangle(cornerRadius: r, style: .continuous)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            // 光斑半径:普通横排 ≈ 面板宽的 1/3;窄而高的竖排由 min 边项兜底,别把整圈点亮。
            let endR = max(min(w, h) * 0.9, max(w, h) * 0.30)
            ZStack {
                ring.stroke(RKColor.domKeys, lineWidth: 3).blur(radius: 7)     // 外圈:向外柔晕
                ring.stroke(RKColor.domKeys, lineWidth: 1.2).blur(radius: 1.5) // 亮芯:贴描边
            }
            .mask(   // 径向遮罩,圆心落在键位处。⚠️ 遮罩画布必须扩到窗口外边距大小:
                     // mask 内容默认只铺到 bounds,bounds 外 = 透明 → 光晕会被硬裁成矩形,
                     // 「圆角弧之外、矩形直角之内」那块楔形漏光就是角上亮尖的来源。
                     //
                     // **热点用固定中心的径向 + .offset(x:) 平移**,不再把 glowX 写进 RadialGradient
                     // 的 center —— 后者每帧改梯度参数,会逼迫整条(含上面两道 blur stroke)遮罩合成
                     // 逐帧重算,是 HUD 打字时主线程 CPU 的一块。offset 是 transform、可下放 render
                     // server,梯度纹理保持静态。位移量与旧版逐像素等价:旧 cx=(m+glowX·w)/(w+2m) →
                     // 圆心 x(点)= m+glowX·w;固定中心在 (w+2m)/2,平移 Δx=(glowX−0.5)·w 后圆心
                     // 落到 m+glowX·w,完全相等。外层显式扩 glowMargin,保住楔形漏光那圈教训。
                ZStack {
                    RadialGradient(stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white.opacity(0.85), location: 0.4),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: 0, endRadius: endR)
                        // 渐变画布至少覆盖完整直径;否则 Column 布局中 endR > w/2 时,
                        // 平移到左右热点会把对侧仍应可见的渐变裁掉。
                        .frame(width: endR * 2, height: endR * 2)
                        .offset(x: (glowX - 0.5) * w)
                }
                .frame(width: w + 2 * HUDView.glowMargin,
                       height: h + 2 * HUDView.glowMargin)
            )
            .mask(   // 外轮廓收形:同心放大的圆角矩形,再把 mask 本身 blur 羽化——硬裁会在裁切线
                     // 处留一条清晰的 peach 圆角轮廓,看起来像面板外又套了一个框(用户 2026-07-12 反馈)。
                RoundedRectangle(cornerRadius: r + Self.haloClip, style: .continuous)
                    .padding(-Self.haloClip)
                    .blur(radius: Self.haloFeather)
            )
        }
        .opacity(intensity)
        .allowsHitTesting(false)
        .onChange(of: tick) { flash() }
    }

    /// 光晕外缘允许超出面板描边的最大距离 + 裁切羽化量。
    /// **`haloClip + 2×haloFeather` 必须 ≤ `HUDView.glowMargin`**,否则羽化后的尾巴伸到窗口
    /// bounds 外、又被裁成方角。
    private static let haloClip: CGFloat = 6
    private static let haloFeather: CGFloat = 3

    /// 一次按键:热点滑到该键方位(0.12s)+ 快亮(0.06s),再余辉衰减(0.45s)。
    /// 快速连打时被下一击打断重启 —— 光点沿边缘持续游走,正是想要的观感。
    private func flash() {
        guard live, active, !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.12)) { glowX = keyX }
        withAnimation(.easeOut(duration: 0.06)) { intensity = 1 }
        withAnimation(.easeOut(duration: 0.45).delay(0.06)) { intensity = 0 }
    }
}
