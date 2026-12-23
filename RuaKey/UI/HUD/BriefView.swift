import SwiftUI

struct BriefView: View {
    let summary: BriefSummary
    var isPreview = false
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                RKIcon(name: "keyboard", size: 15, color: RKColor.domKeys)
                Text(summary.keyboard.displayName).font(RKFont.mono(12))
                    .lineLimit(1).help(summary.keyboard.displayName)
                Spacer(minLength: 4)
                Text(isPreview ? String(localized: "Preview Brief") : String(localized: "Brief"))
                    .font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                Button(action: onDismiss) {
                    RKIcon(name: "xmark", size: 12, color: RKColor.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RKIconPressStyle()).foregroundStyle(RKColor.textSecondary)
                .help(String(localized: "Dismiss Brief"))
                .accessibilityLabel(String(localized: "Dismiss Brief"))
            }
            HStack {
                Text(timeRange).foregroundStyle(RKColor.textSecondary)
                Spacer()
                Text(Self.duration(summary.duration)).foregroundStyle(RKColor.domTime)
            }
            .font(RKFont.mono(11))
            HStack(spacing: 24) {
                keyReadout
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 8) {
                    speedReadout("AVG KPM", value: BriefReadoutValue(kpm: summary.averageKPM))
                    speedReadout("PEAK KPM", value: BriefReadoutValue(count: summary.peakKPM))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 20) {
                smallReadout("CLICKS", value: summary.clicks, icon: "cursorarrow.click", color: RKColor.domMouse)
                Spacer(minLength: 0)
                smallReadout("SCROLL LINES", value: summary.scrollLines, icon: "scroll", color: RKColor.domScroll)
            }
            Rectangle().fill(RKColor.border).frame(height: 1)
            appRows
        }
        .foregroundStyle(RKColor.textPrimary)
        .padding(20)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
    private var keyReadout: some View {
        let value = BriefReadoutValue(count: summary.keystrokes)
        return VStack(alignment: .leading, spacing: 4) {
            Text("KEYSTROKES").font(RKFont.mono(RKFont.RKType.m3)).foregroundStyle(RKColor.textTertiary)
            Text(value.display).font(RKFont.display(RKFont.RKType.d2)).foregroundStyle(RKColor.domKeys)
                .lineLimit(1).minimumScaleFactor(RKFont.RKType.d3 / RKFont.RKType.d2)
                .help(value.full).accessibilityLabel(value.full)
        }
    }
    private func speedReadout(_ label: LocalizedStringKey, value: BriefReadoutValue) -> some View {
        HStack(spacing: 8) {
            Text(label).font(RKFont.mono(RKFont.RKType.m3)).foregroundStyle(RKColor.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(value.display).font(RKFont.mono(RKFont.RKType.m1, weight: .semibold))
                .foregroundStyle(RKColor.domKeys)
                .lineLimit(1).minimumScaleFactor(RKFont.RKType.m2 / RKFont.RKType.m1)
                .layoutPriority(1)
                .help(value.full).accessibilityLabel(value.full)
        }
    }
    private func smallReadout(_ label: LocalizedStringKey, value: Int, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
            HStack(spacing: 6) {
                RKIcon(name: icon, size: 13, color: color, kind: .chart)
                Text(value.formatted()).font(RKFont.mono(15))
            }.foregroundStyle(color)
        }
    }
    @ViewBuilder private var appRows: some View {
        if let active = summary.mostActive, let keys = summary.mostKeys, active.bundleID == keys.bundleID {
            appRow(active, active: active.activeSeconds, keys: keys.keystrokes)
        } else {
            if let active = summary.mostActive { appRow(active, active: active.activeSeconds, keys: nil) }
            if let keys = summary.mostKeys { appRow(keys, active: nil, keys: keys.keystrokes) }
            if summary.mostActive == nil && summary.mostKeys == nil {
                Text("No app activity").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
            }
        }
    }
    private func appRow(_ metric: BriefAppMetric, active: TimeInterval?, keys: Int?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            AppIconView(bundleID: metric.bundleID, size: 18)
            Text(metric.displayName).font(RKFont.mono(11)).lineLimit(1).help(metric.displayName)
            Spacer(minLength: 4)
            if let active {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("MOST ACTIVE").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
                    Text(Self.duration(active)).font(RKFont.mono(11)).foregroundStyle(RKColor.domTime)
                }
            }
            if let keys {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("MOST KEYS").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
                    Text(keys.formatted()).font(RKFont.mono(11)).foregroundStyle(RKColor.domKeys)
                }
            }
        }
    }
    private var timeRange: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        formatter.timeZone = TimeZone(identifier: summary.startedTimeZone)
        let start = formatter.string(from: summary.startedAt)
        formatter.timeZone = TimeZone(identifier: summary.endedTimeZone)
        let end = formatter.string(from: summary.endedAt)
        return "\(start) – \(end)"

    }
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }
}
