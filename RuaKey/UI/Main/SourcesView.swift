import SwiftUI

struct SourcesView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let rows = makeRows()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if rows.isEmpty {
                    ActivityEmptyView(.sources)
                } else {
                    ForEach(rows) { deviceCard($0) }
                }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .task { app.refreshDeviceWindow() }   // 窗口设备统计不在 DaySnapshot 里,进页惰性算(off-main + 窗口缓存)
    }

    // MARK: - Device card

    /// Live 实时状态只在 Day + 看今天时有意义(Week/Month/All 是窗口聚合,无「正在用」概念)。
    private var dayLive: Bool { app.viewRange == .day && app.isViewingToday }

    private func deviceCard(_ row: KeyboardRow) -> some View {
        let live = dayLive && row.isConnected
        let isUnknownKarabinerVirtual = row.isKarabinerVirtual
            && row.transport.caseInsensitiveCompare("unknown") == .orderedSame
        // 双轨制 v3.1:数据(画像/横条/sparkline)一律 domKeys,「这把在用」只由下方 live 灯表达——
        // 不再让整张卡随 live 染绿(旧 §2.4 例外撤销,green 收窄为状态灯独占)。
        let accent: Color = row.keys > 0 ? RKColor.domKeys : RKColor.textTertiary
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RKTransportIcon(transport: row.transport, size: 18, box: 22, color: accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(RKColor.textPrimary)
                    if !row.subtitle.isEmpty {
                        Text(row.subtitle).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                    }
                }
                Spacer()
                RKChip(text: row.transportLabel, tint: RKColor.textTertiary)
                Text(row.keys.formatted(.number))
                    .font(RKFont.mono(12))
                    .foregroundStyle(RKColor.textSecondary)
                    .frame(minWidth: 70, alignment: .trailing)
                    .contentTransition(.numericText())
                    .animation(RKMotion.grow, value: row.keys)
                if dayLive {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(live ? RKColor.stLive : Color.clear)
                            .overlay(Circle().strokeBorder(live ? Color.clear : RKColor.textTertiary, lineWidth: 1))
                            .frame(width: 8, height: 8)
                            .shadow(color: live ? RKColor.stLive.opacity(0.7) : .clear, radius: live ? 4 : 0)
                        Text(live ? "Live" : "Idle").font(.system(size: 12))
                            .foregroundStyle(live ? RKColor.stLive : RKColor.textTertiary)
                    }
                    .frame(minWidth: 56, alignment: .leading)
                }
            }
            if isUnknownKarabinerVirtual {
                Text(String(localized: "// virtual keyboard. transport is not reported by Karabiner"))
                    .font(RKFont.mono(10))
                    .foregroundStyle(RKColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                RKProgressBar(value: row.share)   // 横条 = 击键占比数据(domKeys);生长由组件内 RKMotion.grow 驱动
                Text("\(Int(row.share * 100))%")
                    .font(RKFont.mono(10))
                    .foregroundStyle(RKColor.textTertiary)
                    .frame(width: 36, alignment: .trailing)
                    .contentTransition(.numericText())
                    .animation(RKMotion.grow, value: row.share)
            }
            profileStrip(row, accent: accent)
            deviceSparkline(row, accent: accent)
        }
        .rkPanel()
    }

    // MARK: - Typing profile strip (avg / peak speed + backspace rate)

    /// 每把键盘的窗口聚合打字画像:活跃时均速 / 峰值 / ⌫ 占比(随 viewRange 变,见 AppState.windowDeviceProfiles)。
    /// 配色跟 `accent` 走 —— live 键盘整张卡(横条+三值)用绿、Idle 用橙、无数据用灰(见 CLAUDE.md §2.4 Keyboards 例外)。
    private func profileStrip(_ row: KeyboardRow, accent: Color) -> some View {
        let p = app.windowDeviceProfiles[row.id]
        let hasData = (p?.total ?? 0) > 0
        let c = hasData ? accent : RKColor.textTertiary
        return HStack(spacing: 0) {
            profileStat(String(localized: "AVG"), value: hasData ? "\(p!.avgKPM)" : "—", unit: "kpm",
                        color: c, animValue: Double(p?.avgKPM ?? 0))
            profileStat(String(localized: "PEAK"), value: hasData ? "\(p!.peakKPM)" : "—", unit: "kpm",
                        color: c, animValue: Double(p?.peakKPM ?? 0))
            profileStat(String(localized: "DEL RATE"),
                        value: hasData ? String(format: "%.1f%%", p!.deleteRate * 100) : "—",
                        unit: "", color: c, animValue: (p?.deleteRate ?? 0) * 100)
        }
    }

    /// `animValue` = 数值的连续触发量;切 range 时驱动数字像 HUD 那样滚动跳变(numericText)。
    private func profileStat(_ caption: String, value: String, unit: String,
                            color: Color, animValue: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption).font(RKFont.mono(9)).tracking(0.5).foregroundStyle(RKColor.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(RKFont.mono(15)).foregroundStyle(color)
                    .contentTransition(.numericText())
                    .animation(RKMotion.grow, value: animValue)
                if !unit.isEmpty {
                    Text(unit).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func deviceSparkline(_ row: KeyboardRow, accent: Color) -> some View {
        let trend = app.devicesHistory[row.id] ?? []
        let activeDays = trend.filter { $0.count > 0 }.count
        if activeDays >= 2 {
            RKBarSparkline(values: trend.map(\.count),
                           tint: accent,
                           height: 28)
        } else {
            Text("// new device. not enough data yet")
                .font(RKFont.mono(11))
                .foregroundStyle(RKColor.textTertiary)
                .frame(height: 28, alignment: .center)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Row composition

    private func makeRows() -> [KeyboardRow] {
        Self.makeRows(
            breakdown: app.windowDeviceBreakdown,
            includeConnected: dayLive,
            devices: app.devices,
            identitySnapshot: app.keyboardIdentitySnapshot
        )
    }

    static func makeRows(
        breakdown: [KeyboardBreakdown],
        includeConnected: Bool = true,
        devices: [HIDDeviceInfo],
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [KeyboardRow] {
        let resolver = KeyboardIdentityResolver(snapshot: identitySnapshot)
        let breakdownByKey = Dictionary(uniqueKeysWithValues: breakdown.map { ($0.id, $0) })
        let liveByKey = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        var canonicalIDs = Set(breakdown.filter { $0.keystrokes > 0 }.map(\.id))
        if includeConnected {
            canonicalIDs.formUnion(devices.filter(\.connected).map { resolver.canonicalID(for: $0.id) })
        }

        let rows = canonicalIDs.map { canonicalID -> KeyboardRow in
            let bd = breakdownByKey[canonicalID]
            if canonicalID.hasPrefix("identity:"),
               let identity = identityValue(for: canonicalID, snapshot: identitySnapshot) {
                let memberKeys = identitySnapshot.memberKeysByIdentityID[identity.id] ?? []
                var memberTransports: [String: String] = [:]
                for key in memberKeys.sorted() {
                    let raw = liveByKey[key]?.transport ?? identitySnapshot.devicesByKey[key]?.transport
                    guard let raw, !raw.isEmpty else { continue }
                    memberTransports[raw.lowercased()] = raw
                }
                let transport: String
                let transportLabel: String
                if memberTransports.count > 1 {
                    transport = "multiple"
                    transportLabel = "Multiple"
                } else if let onlyTransport = memberTransports.values.first {
                    transport = onlyTransport
                    transportLabel = TransportIcon.label(transport, deviceName: identity.displayName)
                } else {
                    transport = "unknown"
                    transportLabel = TransportIcon.label(transport, deviceName: identity.displayName)
                }
                return KeyboardRow(
                    id: canonicalID,
                    name: identity.displayName,
                    subtitle: String(localized: "\(String(memberKeys.count)) · keyboards"),
                    transportLabel: transportLabel,
                    transport: transport,
                    keys: bd?.keystrokes ?? 0,
                    share: bd?.share ?? 0,
                    isConnected: memberKeys.contains { liveByKey[$0]?.connected == true },
                    isKarabinerVirtual: false
                )
            }

            let live = liveByKey[canonicalID]
            let metadata = identitySnapshot.devicesByKey[canonicalID]
            let name = live?.displayName ?? metadata?.displayName ?? bd?.displayName ?? canonicalID
            let transport = live?.transport ?? metadata?.transport ?? bd?.transport ?? "unknown"
            let subtitle: String
            if let vendorID = live?.vendorID ?? metadata?.vendorID,
               let productID = live?.productID ?? metadata?.productID {
                subtitle = String(localized: "VID 0x\(String(vendorID, radix: 16, uppercase: true)) · PID 0x\(String(productID, radix: 16, uppercase: true))")
            } else {
                subtitle = includeConnected ? String(localized: "Disconnected") : ""
            }
            return KeyboardRow(
                id: canonicalID,
                name: name,
                subtitle: subtitle,
                transportLabel: TransportIcon.label(transport, deviceName: name),
                transport: transport,
                keys: bd?.keystrokes ?? 0,
                share: bd?.share ?? 0,
                isConnected: live?.connected == true,
                isKarabinerVirtual: isKarabinerVirtualKeyboard(name)
            )
        }
        // 数据量决定顺序；连接状态只驱动 Day/Today 状态灯，不冒充窗口击键量。
        return rows.sorted {
            $0.keys == $1.keys ? $0.name < $1.name : $0.keys > $1.keys
        }
    }

    private static func identityValue(
        for canonicalID: String,
        snapshot: KeyboardIdentitySnapshot
    ) -> KeyboardIdentityValue? {
        let prefix = "identity:"
        guard canonicalID.hasPrefix(prefix) else { return nil }
        return snapshot.identitiesByID[String(canonicalID.dropFirst(prefix.count))]
    }

    private static func isKarabinerVirtualKeyboard(_ displayName: String) -> Bool {
        displayName.localizedCaseInsensitiveContains("karabiner")
    }

}

struct KeyboardRow: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let transportLabel: String
    let transport: String
    let keys: Int
    let share: Double
    let isConnected: Bool
    let isKarabinerVirtual: Bool
}
