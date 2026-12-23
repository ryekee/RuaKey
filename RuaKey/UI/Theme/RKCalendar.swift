import SwiftUI

/// 终端风日历弹层 —— 替代原生 graphical DatePicker。源真 design_system_v2 的
/// comp-datepicker.html:月份导航(不能翻到未来月)、today 描边、选中 peach 填充、
/// 未来日期灰禁用、hover elevated、底部 "Jump to today"。
struct RKCalendarPopover: View {
    let selected: Date
    /// 高亮口径:Day 高亮选中日、Week/Month 高亮整个自然周/月、All 不高亮。
    let highlightRange: ViewRange
    let onSelect: (Date) -> Void

    @State private var displayMonth: Date
    @State private var hoverDay: Int? = nil

    /// 周日为周起点(自然周 周日–周六),跟 `ViewRange.window` 一致 —— 整周高亮正好是一行。
    private let cal: Calendar
    private let today: Date
    private let latestSelectable: Date

    init(selected: Date, highlightRange: ViewRange = .day, calendar: Calendar = .current,
         today: Date = .now, latestSelectable: Date? = nil, onSelect: @escaping (Date) -> Void) {
        self.selected = selected; self.highlightRange = highlightRange; self.onSelect = onSelect
        var cal = calendar; cal.firstWeekday = 1
        self.cal = cal; self.today = cal.startOfDay(for: today)
        self.latestSelectable = cal.startOfDay(for: latestSelectable ?? today)
        _displayMonth = State(initialValue: cal.dateInterval(of: .month, for: selected)?.start ?? selected)
    }

    private var currentMonthStart: Date { cal.dateInterval(of: .month, for: latestSelectable)?.start ?? latestSelectable }
    private var canGoNext: Bool { displayMonth < currentMonthStart }

    private var daysInMonth: Int { cal.range(of: .day, in: .month, for: displayMonth)?.count ?? 30 }
    private var leadingBlanks: Int {
        let wd = cal.component(.weekday, from: displayMonth)   // 1...7
        return (wd - cal.firstWeekday + 7) % 7
    }
    private var dowSymbols: [String] {
        let s = cal.veryShortWeekdaySymbols
        return (0..<7).map { s[(cal.firstWeekday - 1 + $0) % 7] }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 2) {
                ForEach(dowSymbols.indices, id: \.self) { i in
                    Text(dowSymbols[i])
                        .font(RKFont.mono(9))
                        .foregroundStyle(RKColor.textTertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            grid
            footer
        }
        .padding(12)
        .frame(width: 244)
        .background(RKColor.panel)
    }

    private var header: some View {
        HStack(spacing: 0) {
            navButton(systemImage: "chevron.left", disabled: false) {
                displayMonth = cal.date(byAdding: .month, value: -1, to: displayMonth) ?? displayMonth
            }
            Text(TimePresentation.monthYear(displayMonth, calendar: cal, wide: true).uppercased())
                .font(RKFont.display(13))
                .tracking(0.6)
                .foregroundStyle(RKColor.amber)
                .frame(maxWidth: .infinity)
            navButton(systemImage: "chevron.right", disabled: !canGoNext) {
                guard canGoNext else { return }
                displayMonth = cal.date(byAdding: .month, value: 1, to: displayMonth) ?? displayMonth
            }
        }
        .padding(.bottom, 10)
    }

    private func navButton(systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RKIcon(name: systemImage, size: 12, color: RKColor.textSecondary)
                .padding(4)
        }
        .buttonStyle(RKIconPressStyle())
        .accessibilityLabel(systemImage == "chevron.left" ? Text("Previous month") : Text("Next month"))
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    private var grid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        // 前导空格(值 0) + 日子(值 1...N)合成一个数组,用「位置下标」做 id。原先两个 ForEach
        // (空格 id 0/1/2…、日子 id 1/2…)在同一 LazyVGrid 里 id 撞车,SwiftUI 会丢弃/错位重复
        // id 的单元格 → 日期串列。单个 ForEach + offset id 彻底避开。
        let cells: [Int] = Array(repeating: 0, count: leadingBlanks) + Array(1...daysInMonth)
        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                if day == 0 {
                    Color.clear.frame(maxWidth: .infinity, minHeight: 28)
                } else {
                    dayCell(day)
                }
            }
        }
    }

    private func dayCell(_ day: Int) -> some View {
        let date = cal.date(byAdding: .day, value: day - 1, to: displayMonth) ?? displayMonth
        let dayStart = cal.startOfDay(for: date)
        let isFuture = dayStart > latestSelectable
        let isToday = cal.isDate(dayStart, inSameDayAs: today)
        // 选中周期:Day=选中日、Week/Month=自然周/月、All=不高亮。
        let win = highlightRange.window(anchor: selected, calendar: cal)
        let inPeriod = highlightRange != .all && dayStart >= win.start && dayStart < win.end
        let isDayMode = highlightRange == .day
        let isHover = hoverDay == day && !inPeriod && !isFuture
        // Day:选中日实心琥珀 + onAccent 文字(同原样)。Week/Month:整周期淡琥珀带,文字保持常规。
        let fill: Color = isDayMode
            ? (inPeriod ? RKColor.amber : (isHover ? RKColor.elevated : Color.clear))
            : (inPeriod ? RKColor.amber.opacity(0.22) : (isHover ? RKColor.elevated : Color.clear))
        let textColor: Color = isFuture ? RKColor.textTertiary
            : (isDayMode && inPeriod ? RKColor.onAccent : RKColor.textPrimary)

        return Button {
            guard !isFuture else { return }
            onSelect(dayStart)
        } label: {
            Text("\(day)")
                .font(RKFont.mono(11))
                .foregroundStyle(textColor)
                .opacity(isFuture ? 0.3 : 1)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isToday && !inPeriod ? RKColor.amber.opacity(0.5) : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .onHover { hoverDay = $0 ? day : (hoverDay == day ? nil : hoverDay) }
    }

    private var footer: some View {
        Button {
            onSelect(today)
        } label: {
            HStack(spacing: 6) {
                RKIcon(name: "arrow.counterclockwise", size: 11, color: RKColor.amber)
                Text("Jump to today").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(RKColor.amber)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.elevated))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.border, lineWidth: 1))
        }
        .buttonStyle(RKIconPressStyle())
        .padding(.top, 10)
    }
}
