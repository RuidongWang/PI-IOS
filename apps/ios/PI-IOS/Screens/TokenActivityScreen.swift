import SwiftUI
import Charts

struct TokenActivityLink: View {
    let hostID: UUID

    var body: some View {
        PIGroup {
            NavigationLink {
                TokenActivityScreen(hostID: hostID)
            } label: {
                PIListRow(title: "Token 活动", subtitle: "用量趋势与每日热力图", icon: "chart.bar.xaxis", iconTint: PIColor.accent,
                          showsChevron: true, showsDivider: false)
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityIdentifier("tasks.tokenActivity")
        }
    }
}

struct TokenActivityScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.timeZone) private var timeZone
    let hostID: UUID

    var body: some View {
        SettingsPage(title: "Token 活动") {
            if let host = model.currentHost, host.id == hostID {
                HStack(spacing: 6) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PIColor.text3)
                        .accessibilityHidden(true)
                    Text(host.name)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                }
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 6)
                .background(PIColor.surface2, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(PIColor.separator.opacity(0.6), lineWidth: PIMetrics.hairline)
                )
                if connection.tasks.syncing && connection.tasks.index?.lastSync == nil {
                    ProgressView("正在同步用量…").frame(maxWidth: .infinity)
                } else if let index = connection.tasks.index, index.binding == connection.tasks.binding,
                   index.binding.hostID == hostID, !connection.state.isOnline || connection.supportsTaskHistory {
                    TokenActivityContent(index: index, timeZone: timeZone)
                        .id(index.binding)
                    if let error = connection.tasks.usageError ?? connection.tasks.error {
                        PIInlineMessage(kind: .warning, text: error)
                    }
                    if let date = index.lastSync {
                        let label = connection.state.isOnline ? "上次同步" : "离线 · 上次同步"
                        Text("\(label) \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(PIFont.caption).foregroundStyle(PIColor.text2)
                    }
                } else {
                    VStack(spacing: PISpacing.s12) {
                        PIEmptyState(title: "暂无统计数据", icon: "chart.bar.xaxis")
                        WorkspaceFieldNote(text: unavailable)
                    }
                }
            }
        }
        .refreshable {
            if connection.currentHostID == hostID { await connection.refreshTasks() }
        }
    }

    private var unavailable: String {
        if let error = connection.tasks.error { return error }
        if !connection.state.isOnline { return "连接服务器后可同步任务用量。" }
        if !connection.supportsTaskHistory { return "当前服务器未提供任务历史，请升级 PI-adaptor 至 0.1.6 或更高版本。" }
        return "下拉刷新以同步任务用量。"
    }
}

private struct TokenActivityContent: View {
    @EnvironmentObject private var connection: ConnectionModel
    let index: TaskIndex
    let timeZone: TimeZone
    @State private var activity: TokenActivity?
    @State private var selectedYear: Int?
    @State private var now = Date()
    @State private var readFailed = false

    private struct Source: Equatable {
        let revision: UInt64?
        let now: Date
        let timeZone: TimeZone
    }

    var body: some View {
        let source = Source(revision: index.usageRevision, now: now, timeZone: timeZone)
        Group {
            if readFailed {
                Button("无法读取本机用量，点此重试") { now = Date() }
            } else if let activity, activity.total.turns > 0 {
                let year = selectedYear ?? activity.calendar.component(.year, from: activity.today)
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    summary(activity, year: year)
                    TokenActivityChart(series: activity.periods(in: year), calendar: activity.calendar)
                    Text("按本机时区和任务结束日统计。删除会话或项目后，已记录的用量仍计入总量。")
                        .font(PIFont.caption).foregroundStyle(PIColor.text2)
                }
            } else if let activity {
                let reason = activity.total.missing > 0 ? "已结束的任务暂未上报 Token 用量。" : "任务结束并上报用量后，活动会显示在这里。"
                VStack(spacing: PISpacing.s12) {
                    PIEmptyState(title: "暂无 Token 活动", icon: "chart.bar.xaxis")
                    WorkspaceFieldNote(text: reason)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .task(id: source) {
            do {
                let value = try await connection.cacheStore.worker.tokenActivity(index, now: now, timeZone: timeZone)
                guard !Task.isCancelled else { return }
                if let selectedYear, !value.years.contains(selectedYear) { self.selectedYear = nil }
                activity = value
                readFailed = false
            } catch {
                if !Task.isCancelled { readFailed = true }
            }
        }
    }

    private func summary(_ activity: TokenActivity, year: Int) -> some View {
        PICard {
            Text("累计 Token")
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text2)
            Text(activity.total.total.formatted())
                .font(.largeTitle.bold().monospacedDigit())
                .foregroundStyle(PIColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("累计 Token")
                .accessibilityValue(activity.total.total.formatted())
                .accessibilityIdentifier("tokens.total")
            HStack(spacing: PISpacing.s8) {
                statChip(icon: "calendar", text: "活跃 \(activity.activeDays) 天")
                statChip(icon: "arrow.triangle.2.circlepath", text: "\(activity.total.turns) 轮任务")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if activity.years.count > 1 {
                    Menu {
                        Picker("年份", selection: Binding(get: { year }, set: { selectedYear = $0 })) {
                            ForEach(activity.years, id: \.self) { year in Text("\(String(year)) 年").tag(year) }
                        }
                    } label: {
                        HStack(spacing: PISpacing.s4) {
                            Text(String(year))
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                    }
                    .accessibilityIdentifier("tokens.year")
                } else {
                    Text(String(year)).foregroundStyle(PIColor.text2)
                }
            }
        }
    }

    private func statChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PIColor.text3)
                .accessibilityHidden(true)
            Text(text)
                .font(PIFont.metaSmall.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(PIColor.text2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(PIColor.surface2, in: Capsule())
    }
}

private struct TokenActivityChart: View {
    private enum Mode: String, CaseIterable {
        case day = "每天", week = "每周", cumulative = "累计总量"
    }

    let series: TokenActivity.Series
    let calendar: Calendar
    @State private var mode: Mode = .day
    @State private var selected: Int?

    private var periods: [TokenActivity.Period] {
        switch mode {
        case .day: series.days
        case .week: series.weeks
        case .cumulative: series.cumulative
        }
    }

    var body: some View {
        let last = periods.lastIndex { $0.usage.turns > 0 } ?? max(0, periods.count - 1)
        let offset = min(max(0, selected ?? last), max(0, periods.count - 1))
        VStack(spacing: PISpacing.s16) {
            Picker("统计方式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, _ in selected = nil }
            .onChange(of: series.days.first?.start) { _, _ in selected = nil }
            if periods.indices.contains(offset) {
                PICard {
                    if mode == .day {
                        TokenHeatmap(days: periods, calendar: calendar, selection: offset) { selected = $0 }
                            .id(series.days.first?.start)
                    } else {
                        trend(periods, offset: offset)
                    }
                }
                details(periods[offset], offset: offset, count: periods.count)
            }
        }
    }

    private func trend(_ periods: [TokenActivity.Period], offset: Int) -> some View {
        let monthStarts = periods.indices.filter { index in
            index == 0 || !calendar.isDate(periods[index].start, equalTo: periods[index - 1].start, toGranularity: .month)
        }
        let step = max(1, (monthStarts.count + 5) / 6)
        let axis = stride(from: 0, to: monthStarts.count, by: step).map { monthStarts[$0] }
        return Chart {
            ForEach(periods.indices, id: \.self) { position in
                let period = periods[position]
                if mode == .week {
                    RectangleMark(xStart: .value("周开始", Double(position) - 0.37),
                                  xEnd: .value("周结束", Double(position) + 0.37),
                                  yStart: .value("基线", 0), yEnd: .value("Token", period.amount))
                        .cornerRadius(1.5).foregroundStyle(PIColor.accent.opacity(position == offset ? 1 : 0.52))
                        .accessibilityLabel(periodLabel(period))
                        .accessibilityValue(period.usage.total.formatted())
                } else {
                    AreaMark(x: .value("日", position), y: .value("Token", period.amount))
                        .foregroundStyle(LinearGradient(colors: [PIColor.accent.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("日", position), y: .value("Token", period.amount))
                        .foregroundStyle(PIColor.accent)
                }
            }
            if mode == .cumulative {
                RuleMark(x: .value("选中", offset)).foregroundStyle(PIColor.text3.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(x: .value("选中", offset), y: .value("Token", periods[offset].amount))
                    .foregroundStyle(PIColor.accent)
            }
        }
        .chartXScale(domain: -0.5...(Double(periods.count) - 0.5))
        .chartXAxis {
            AxisMarks(values: axis) { value in
                if let index = value.as(Int.self), periods.indices.contains(index) {
                    AxisValueLabel { Text("\(calendar.component(.month, from: periods[index].start))月") }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                if let amount = value.as(Double.self) {
                    AxisValueLabel { Text(amount.formatted(.number.notation(.compactName))) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Color.clear.contentShape(Rectangle()).onTapGesture { point in
                        guard plot.contains(point), let x: Double = proxy.value(atX: point.x - plot.minX) else { return }
                        selected = min(max(Int(x.rounded()), 0), periods.count - 1)
                    }
                }
            }
        }
        .accessibilityIdentifier("tokens.trend")
        .frame(height: 162)
    }

    private func details(_ period: TokenActivity.Period, offset: Int, count: Int) -> some View {
        let usage = period.usage
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(spacing: 0) {
                Text(periodLabel(period)).font(PIFont.listTitle).foregroundStyle(PIColor.text)
                    .accessibilityIdentifier("tokens.period")
                Spacer(minLength: 0)
                stepButton(-1, offset: offset, count: count)
                stepButton(1, offset: offset, count: count)
            }
            if usage.turns > 0 {
                PICard {
                    LabeledContent("总计", value: "\(usage.total.formatted()) Token")
                        .font(PIFont.button).foregroundStyle(PIColor.text)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("总计")
                        .accessibilityValue("\(usage.total.formatted()) Token")
                        .accessibilityIdentifier("tokens.periodTotal")
                    PIRowDivider(leadingInset: 0).padding(.vertical, PISpacing.s4)
                    metric("输入", usage.input)
                    metric("输出", usage.output)
                    metric("缓存读取", usage.cacheRead)
                    metric("缓存写入", usage.cacheWrite)
                    let other = usage.total - usage.input - usage.output - usage.cacheRead - usage.cacheWrite
                    if other > 0 { metric("未分类", other) }
                }
                .font(PIFont.body.monospacedDigit())
            } else {
                Text(usage.missing > 0 ? "用量未上报" : "这段时间暂无用量记录").foregroundStyle(PIColor.text2)
            }
            if usage.turns > 0, usage.partial + usage.missing > 0 {
                Text("部分统计 · \(usage.partial + usage.missing) 轮用量缺失或不完整")
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
        }
    }

    private func metric(_ title: String, _ amount: Decimal) -> some View {
        LabeledContent {
            Text(amount.formatted()).foregroundStyle(PIColor.text)
        } label: {
            Text(title).foregroundStyle(PIColor.text2)
        }
    }

    private func periodLabel(_ period: TokenActivity.Period) -> String {
        let date = period.start.formatted(.dateTime.month().day())
        switch mode {
        case .day: return period.start.formatted(.dateTime.month().day().weekday())
        case .week: return date + " – " + period.end.formatted(.dateTime.month().day())
        case .cumulative: return "截至 " + date
        }
    }

    private func stepButton(_ direction: Int, offset: Int, count: Int) -> some View {
        Button { selected = offset + direction } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(PIFont.button).frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel((direction < 0 ? "上一" : "下一") + (mode == .week ? "周" : "天"))
        .disabled(!(0..<count).contains(offset + direction))
    }
}
