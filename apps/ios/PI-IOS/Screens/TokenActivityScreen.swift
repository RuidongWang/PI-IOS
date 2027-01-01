import SwiftUI
import Charts

struct TokenActivityLink: View {
    let hostID: UUID
    var identifier = "tasks.tokenActivity"

    var body: some View {
        PIGroup {
            NavigationLink {
                TokenActivityScreen(hostID: hostID)
            } label: {
                PIListRow(title: "Token 活动", subtitle: "用量趋势与每日热力图", icon: "chart.bar.xaxis", iconTint: PIColor.accent,
                          showsChevron: true, showsDivider: false)
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityIdentifier(identifier)
        }
    }
}

struct TokenActivityScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @Environment(\.timeZone) private var timeZone
    let hostID: UUID

    var body: some View {
        SettingsPage(title: "Token 活动") {
            if let host = model.currentHost, host.id == hostID {
                PISectionHeader(text: host.name)
                let tasks = connection.tasks
                if let error = tasks.usageError ?? tasks.error {
                    PIInlineMessage(kind: .warning, text: error)
                }
                if let error = tasks.botsUsageError {
                    PIInlineMessage(kind: .warning, text: error)
                } else if connection.state.isOnline, connection.info?.supports(.workspace) == true,
                          connection.info?.supports(.botsTokenUsage) != true {
                    PIInlineMessage(kind: .info, text: "升级 PI-adaptor 后可同步新的 Bots 用量。")
                }
                if let index = tasks.index, index.binding == tasks.binding,
                   index.binding.hostID == hostID, !connection.state.isOnline || connection.supportsTaskHistory {
                    TokenActivityContent(index: index, timeZone: timeZone)
                        .id(index.binding)
                    if let date = index.lastSync {
                        let label = connection.state.isOnline ? "上次同步" : "离线 · 上次同步"
                        Text("\(label) \(date.formatted(date: .abbreviated, time: .shortened))").piCaption()
                    }
                } else if tasks.syncing || tasks.botsUsageJob != nil {
                    ProgressView("正在同步用量…").frame(maxWidth: .infinity)
                } else if tasks.error == nil {
                    PIEmptyState(title: "暂无统计数据", detail: unavailable, icon: "chart.bar.xaxis")
                }
            }
        }
        .task(id: connection.onlineTaskBinding) {
            if connection.currentHostID == hostID { connection.scheduleBotsUsageSync() }
        }
        .refreshable {
            guard connection.currentHostID == hostID else { return }
            connection.scheduleBotsUsageSync()
            await connection.refreshTasks()
            await connection.tasks.botsUsageJob?.value
        }
    }

    private var unavailable: String {
        if !connection.state.isOnline { return "连接服务器后可同步任务用量。" }
        if !connection.supportsTaskHistory { return "当前服务器未提供任务历史，请升级 PI-adaptor 至 0.1.6 或更高版本。" }
        return "下拉刷新以同步任务用量。"
    }
}

private struct TokenActivityContent: View {
    @Environment(ConnectionModel.self) private var connection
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
                PIStatusBanner(kind: .danger, text: "无法读取本机用量", actionTitle: "重试") { now = Date() }
            } else if let activity, activity.total.hasUsage {
                let year = selectedYear ?? activity.calendar.component(.year, from: activity.today)
                let showsBots = activity.total.hasBots
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    summary(activity, year: year)
                    TokenActivityChart(series: activity.periods(in: year), calendar: activity.calendar, showsBots: showsBots)
                    Text(showsBots
                         ? "按本机时区统计。会话按任务结束日计入，Bots 按当前设备的模型回执日期计入。删除内容后保留用量。"
                         : "按本机时区和任务结束日统计。删除会话或项目后保留用量。")
                        .piCaption()
                }
            } else if connection.tasks.syncing || connection.tasks.botsUsageJob != nil {
                ProgressView("正在同步用量…").frame(maxWidth: .infinity)
            } else if let activity {
                if activity.total.hasRecords {
                    PIEmptyState(title: "用量未上报", detail: "模型尚未上报 Token 用量，已保留这条记录。", icon: "chart.bar.xaxis")
                } else {
                    PIEmptyState(title: "暂无 Token 活动", detail: "模型上报用量后，活动会显示在这里。", icon: "chart.bar.xaxis")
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

    private func sourceRow(_ title: String, count: String, amount: String) -> some View {
        HStack(spacing: PISpacing.s8) {
            Text(title).piCaptionStrong(PIColor.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(count).piCaption()
                .lineLimit(1)
            Spacer(minLength: PISpacing.s4)
            Text(amount).piCaptionStrong(PIColor.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(count)")
        .accessibilityValue(amount)
    }

    private func summary(_ activity: TokenActivity, year: Int) -> some View {
        PICard {
            let total = activity.total
            HStack(spacing: PISpacing.s8) {
                Text("累计 Token").piCaptionStrong()
                    .lineLimit(1)
                    .accessibilityHidden(true)
                Spacer(minLength: PISpacing.s4)
                Text("活跃 \(activity.activeDays) 天").piCaption().monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(total.total.formatted())
                .font(.largeTitle.bold().monospacedDigit())
                .foregroundStyle(PIColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("累计 Token")
                .accessibilityValue(total.total.formatted())
                .accessibilityIdentifier("tokens.total")
            if total.hasBots {
                sourceRow("会话", count: "\(total.turns) 轮", amount: total.sessionAmount)
                sourceRow("Bots", count: "\(total.botsCalls + total.botsMissing) 次调用", amount: total.botsAmount)
                    .accessibilityIdentifier("tokens.botsTotal")
            } else {
                Text("会话 \(total.turns) 轮").piCaption().monospacedDigit()
            }
            if total.missing + total.partial > 0 {
                PIInlineMessage(kind: .warning, text: "有 \(total.missing + total.partial) 条记录的用量未上报或不完整")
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
}

private extension TokenTotals {
    var sessionAmount: String {
        turns == 0 && missing > botsMissing ? "未上报" : sessionTotal.formatted()
    }

    var botsAmount: String {
        botsCalls == 0 && botsMissing > 0 ? "未上报" : botsTotal.formatted()
    }
}

private struct TokenActivityChart: View {
    private enum Mode: String, CaseIterable {
        case day = "每天", week = "每周", cumulative = "累计总量"
    }

    let series: TokenActivity.Series
    let calendar: Calendar
    let showsBots: Bool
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
        let last = periods.lastIndex { $0.usage.hasUsage } ?? max(0, periods.count - 1)
        let offset = min(max(0, selected ?? last), max(0, periods.count - 1))
        VStack(spacing: PISpacing.s16) {
            PISegmentedControl(
                items: Mode.allCases.map { PISegmentedItem(value: $0, title: $0.rawValue) },
                selection: $mode
            )
            .onChange(of: mode) { _, _ in selected = nil }
            .onChange(of: series.days.first?.start) { _, _ in selected = nil }
            if periods.indices.contains(offset) {
                PICard {
                    if mode == .day {
                        TokenHeatmap(days: periods, calendar: calendar, selection: offset) { selected = $0 }
                            .id(series.days.first?.start)
                    } else {
                        trend(periods, offset: offset)
                            // 周柱图与累计折线使用不同坐标域，切换时避免插值出负宽度。
                            .id(mode)
                            .transaction { $0.animation = nil }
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
                Text(periodLabel(period)).piRowTitle()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityIdentifier("tokens.period")
                Spacer(minLength: PISpacing.s4)
                stepButton(-1, offset: offset, count: count)
                stepButton(1, offset: offset, count: count)
            }
            if usage.hasUsage {
                let other = usage.total - usage.input - usage.output - usage.cacheRead - usage.cacheWrite
                PIGroup {
                    PIFormRow(showsDivider: true, minHeight: PIMetrics.minHitTarget) {
                        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                            Text("总计")
                                .font(PIFont.button)
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: PISpacing.s8)
                            Text("\(usage.total.formatted()) Token")
                                .font(PIFont.button.monospacedDigit())
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("总计")
                        .accessibilityValue("\(usage.total.formatted()) Token")
                        .accessibilityIdentifier("tokens.periodTotal")
                    }
                    if showsBots {
                        PIKeyValueRow(title: "其中 Bots", value: usage.botsAmount)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("其中 Bots")
                            .accessibilityValue(usage.botsAmount)
                            .accessibilityIdentifier("tokens.periodBots")
                    }
                    PIKeyValueRow(title: "输入", value: usage.input.formatted())
                    PIKeyValueRow(title: "输出", value: usage.output.formatted())
                    PIKeyValueRow(title: "缓存读取", value: usage.cacheRead.formatted())
                    PIKeyValueRow(title: "缓存写入", value: usage.cacheWrite.formatted(), showsDivider: other > 0)
                    if other > 0 {
                        PIKeyValueRow(title: "未分类", value: other.formatted(), showsDivider: false)
                    }
                }
            } else {
                Text(usage.missing > 0 ? "用量未上报" : "这段时间暂无用量记录")
                    .piCaption()
                    .padding(.horizontal, PISpacing.s8)
            }
            if usage.hasUsage, usage.partial + usage.missing > 0 {
                Text("部分统计 · \(usage.partial + usage.missing) 条用量缺失或不完整").piCaption()
            }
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
