import Charts
import SwiftUI

struct ReadingActivityView: View {
    @State private var days = 30
    @State private var offset = 0
    @State private var bookKey: String?
    @State private var selectedDay: Date?

    var body: some View {
        TimelineView(.everyMinute) { context in
            let end = Calendar.current.date(byAdding: .day, value: -offset, to: context.date)!
            let report = ReadingReport(ending: end, days: days, bookKey: bookKey,
                                       history: ReadingTracker.shared.history)
            VStack(spacing: 0) {
                controls(report)
                Divider()
                if report.books.isEmpty {
                    empty(report, today: context.date)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            summary(report)
                            ActivityCharts(report: report, selectedDay: $selectedDay)
                            BookBreakdown(report: report, selection: $bookKey)
                            Text("仅在阅读窗口处于前台时计时，连续 5 分钟无操作自动暂停。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(22)
                    }
                }
            }
        }
        .frame(minWidth: 620, minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func controls(_ report: ReadingReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button { offset += days } label: { Label("上一周期", systemImage: "chevron.left") }
                    .disabled(report.earlierActivity == nil)
                    .help("上一周期")
                Text(ActivityText.period(report.dates.first!, report.dates.last!))
                    .font(.headline)
                    .monospacedDigit()
                Button { offset = max(0, offset - days) } label: { Label("下一周期", systemImage: "chevron.right") }
                    .disabled(offset == 0)
                    .help("下一周期")
                Button("回到今天") { offset = 0 }.disabled(offset == 0)
                    .help("回到最近一个周期")
                Spacer()
                Picker("统计周期", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) 天").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .labelStyle(.iconOnly)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
    }

    private func empty(_ report: ReadingReport, today: Date) -> some View {
        ContentUnavailableView {
            Label("本周期暂无阅读记录", systemImage: "chart.bar")
        } description: {
            Text("打开一本书开始阅读后，这里会自动统计你的阅读时长（仅保存在本机）。")
        } actions: {
            if let date = report.earlierActivity {
                Button("查看更早的阅读记录") {
                    offset = ReadingReport.periodOffset(containing: date, today: today, days: days)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ report: ReadingReport) -> some View {
        HStack(spacing: 12) {
            figure("阅读时长", duration(report.total), "clock")
            figure("日均时长", duration(report.total / Double(days)), "calendar")
            figure("阅读天数", "\(report.readingDays) / \(days) 天", "book")
        }
    }

    private func figure(_ name: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(name).foregroundStyle(.secondary) } icon: {
                Image(systemName: icon).foregroundStyle(.blue)
            }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 面向用户的中文文案与日期格式，固定简体中文，不随系统语言变化。
private enum ActivityText {
    static var locale: Locale { Locale(identifier: "zh_CN") }

    /// 周期范围，如「11月29日 – 12月28日」；跨年时两端都带年份。
    static func period(_ start: Date, _ end: Date) -> String {
        let calendar = Calendar.current
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let format = sameYear ? Date.FormatStyle.dateTime.month().day().locale(locale)
                              : Date.FormatStyle.dateTime.year().month().day().locale(locale)
        return "\(start.formatted(format)) – \(end.formatted(format))"
    }

    /// 周日视图的横轴标签，如「周一」「12月28日」。
    static func axisLabel(_ date: Date, weekly: Bool) -> String {
        let style = weekly ? Date.FormatStyle.dateTime.weekday(.abbreviated)
                           : Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date.formatted(style.locale(locale))
    }

    /// 悬浮与选中时的完整日期，如「12月28日星期日」。
    static func fullDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle.dateTime.month().day().weekday(.wide).locale(locale))
    }
}

/// 中文可读时长：满 1 分钟后省略秒，如「38 分钟」「2 小时 15 分钟」。
private func duration(_ seconds: TimeInterval) -> String {
    let value = Int(seconds)
    if value < 60 { return "\(value) 秒" }
    if value < 3600 { return "\(value / 60) 分钟" }
    return value / 60 % 60 == 0 ? "\(value / 3600) 小时" : "\(value / 3600) 小时 \(value / 60 % 60) 分钟"
}

/// 刻度固定单一单位取整，让每个标签独立可读（「30分」而非「0.5时」）。
private struct ValueAxis {
    let unit: Double
    let suffix: String
    let step: Double
    let top: Double

    init(peak: TimeInterval) {
        let candidates: [Double]
        if peak < 60 {
            (unit, suffix) = (1, " 秒")
            candidates = [1, 2, 5, 10, 15, 20, 30]
        } else if peak < 90 * 60 {
            (unit, suffix) = (60, " 分")
            candidates = [1, 2, 5, 10, 15, 20, 30]
        } else {
            (unit, suffix) = (3600, " 时")
            candidates = [1, 2, 3, 4, 6, 8, 12, 24, 48, 100]
        }
        // 以整秒向下取整再换算，避免 2 分 0.4 秒多撑出一格空的 3 分。
        let value = peak.rounded(.down) / unit
        step = candidates.first { value / $0 <= 4 } ?? candidates.last!
        top = max(1, (value / step).rounded(.up)) * step
    }

    var ticks: [Double] { stride(from: 0, through: top, by: step).map { $0 } }

    func label(_ value: Double) -> String { value == 0 ? "0" : "\(Int(value))\(suffix)" }
}

private struct ActivityCharts: View {
    let report: ReadingReport
    @Binding var selectedDay: Date?

    private var dayIndex: Binding<Int?> {
        Binding(get: { selectedDay.flatMap { report.dates.firstIndex(of: $0) } },
                set: { selectedDay = $0.map { report.dates[$0] } })
    }

    var body: some View {
        let day = dayIndex.wrappedValue
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("每日阅读").font(.headline)
                    Spacer()
                    Text(day == nil ? "点击某天柱状图可查看当天时段分布" : "再次点击该柱状图可清除筛选")
                        .font(.callout).foregroundStyle(.tertiary)
                }
                ActivityChart(values: report.daily,
                              labels: report.dates.map { ActivityText.axisLabel($0, weekly: report.daily.count == 7) },
                              details: report.dates.map(ActivityText.fullDate),
                              step: report.daily.count == 7 ? 1 : report.daily.count == 30 ? 4 : 14,
                              selection: dayIndex)
                    .frame(height: 160)
                Text("本周期最长连续阅读 \(report.longestStreak) 天")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            .activityPanel()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("全天时段分布").font(.headline)
                    Text(day.map { ActivityText.fullDate(report.dates[$0]) + " · 仅看这天" }
                         ?? "全部 \(report.daily.count) 天")
                        .foregroundStyle(day == nil ? Color.secondary : Color.blue)
                }
                ActivityChart(values: day.map { report.hourlyByDay[$0] } ?? report.hourly,
                              labels: (0..<24).map { String(format: "%02d", $0) },
                              details: (0..<24).map { String(format: "%02d:00–%02d:00", $0, $0 + 1) },
                              step: 2)
                    .frame(height: 140)
            }
            .activityPanel()
        }
    }
}

private extension View {
    func activityPanel() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary, lineWidth: 0.5))
    }
}

private struct ActivityChart: View {
    let values: [TimeInterval]
    let labels: [String]
    let details: [String]
    let step: Int
    /// When given, a click selects a bar and a second click clears it.
    var selection: Binding<Int?>?
    @State private var hover: Int?
    @State private var plotWidth: CGFloat = 0

    // Few wide slots would otherwise draw slabs; keep bars slim.
    private var barWidth: MarkDimension {
        guard plotWidth > 0 else { return .ratio(0.7) }
        return .fixed(min(plotWidth / CGFloat(values.count) * 0.7, 40))
    }

    var body: some View {
        let peak = values.indices.max { values[$0] < values[$1] } ?? 0
        let selected = selection?.wrappedValue.flatMap { values.indices.contains($0) ? $0 : nil }
        let focus = hover ?? selected
        let index = focus ?? peak
        let axis = ValueAxis(peak: values[peak])
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if values[peak] > 0 || focus != nil {
                    Text("\(focus == nil ? "高峰 · " : "")\(details[index]) · \(duration(values[index]))")
                        .monospacedDigit()
                } else {
                    Text("无阅读记录")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Chart(values.indices, id: \.self) { i in
                BarMark(x: .value("Period", String(i)), y: .value("Time", values[i] / axis.unit),
                        width: barWidth)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    .foregroundStyle(Color.blue.gradient)
                    .opacity(focus == nil || i == focus || i == selected ? 1 : 0.35)
                    .accessibilityLabel(details[i])
                    .accessibilityValue(duration(values[i]))
            }
            .chartXAxis {
                AxisMarks { tick in
                    if let raw = tick.as(String.self), let i = Int(raw), i.isMultiple(of: step), labels.indices.contains(i) {
                        AxisValueLabel {
                            Text(labels[i]).foregroundStyle(i == selected ? Color.blue : Color.secondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: axis.ticks) { tick in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: tick.index == 0 ? [] : [2, 3]))
                    AxisValueLabel {
                        if let value = tick.as(Double.self) { Text(axis.label(value)).monospacedDigit() }
                    }
                }
            }
            .chartYScale(domain: 0...axis.top)
            .chartPlotStyle {
                // 标准 macOS 14 写法，不依赖 onGeometryChange 的版本回部署。
                $0.background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { plotWidth = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, width in plotWidth = width }
                    }
                )
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase { hover = bar(at: point, proxy, geometry) } else { hover = nil }
                        }
                        .onTapGesture { point in
                            guard let selection, let i = bar(at: point, proxy, geometry) else { return }
                            selection.wrappedValue = selection.wrappedValue == i ? nil : i
                        }
                }
            }
        }
    }

    private func bar(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> Int? {
        guard let frame = proxy.plotFrame else { return nil }
        let plot = geometry[frame]
        guard plot.insetBy(dx: 0, dy: -24).contains(point) else { return nil }
        return proxy.value(atX: point.x - plot.minX, as: String.self).flatMap(Int.init)
    }
}

private struct BookBreakdown: View {
    let report: ReadingReport
    @Binding var selection: String?

    var body: some View {
        let total = report.books.reduce(0) { $0 + $1.seconds }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("按书籍统计（\(report.books.count)）").font(.headline)
                Spacer()
                Text("时长").foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.trailing, 22)
            ForEach(report.books) { book in
                let selected = selection == book.id
                Button { selection = selected ? nil : book.id } label: {
                    HStack {
                        Text(book.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        ShareBar(fraction: book.seconds / max(total, 1))
                        Text(duration(book.seconds)).frame(width: 110, alignment: .trailing)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? AnyShapeStyle(.blue) : AnyShapeStyle(.tertiary))
                            .frame(width: 14)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .foregroundStyle(selection == nil || selected ? .primary : .secondary)
                    .background(selected ? Color.blue.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(selected ? "显示全部书籍" : "只看《\(book.title)》")
            }
        }
        .monospacedDigit()
        .activityPanel()
    }
}

/// Unlike a progress view, an empty share draws no knob at the start.
private struct ShareBar: View {
    let fraction: Double
    private static let width: CGFloat = 110

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .overlay(alignment: .leading) {
                if fraction > 0 {
                    Capsule().fill(.blue).frame(width: max(6, Self.width * min(fraction, 1)))
                }
            }
            .frame(width: Self.width, height: 6)
            .accessibilityHidden(true)
    }
}
