import SwiftUI
import PIiOSCore

private let audience = ["project": "项目共享", "personal": "仅私聊", "bot": "指定助手的私聊", "topic": "指定讨论"]

struct WorkspaceMemories: View {
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        let allMemories = store.board?.memories ?? []
        WorkspacePage {
            if allMemories.isEmpty {
                PIEmptyState(
                    title: "还没有保存的记忆",
                    detail: "仅保存你确认过的内容。",
                    actionTitle: "新增记忆",
                    action: addMemory,
                    icon: "bookmark"
                )
            } else {
                ForEach(["project", "personal", "bot", "topic"], id: \.self) { scope in
                    let entries = allMemories.filter { $0.scope == scope }
                    if !entries.isEmpty {
                        PIGroup("\(audience[scope] ?? "") · \(entries.count)") {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, memory in
                                VStack(spacing: 0) {
                                    WorkspaceLink(route: .memory(memory.id, "", ""), minHeight: nil) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(memory.text)
                                                .font(PIFont.body)
                                                .foregroundStyle(memory.enabled ? PIColor.text : PIColor.text2)
                                                .lineLimit(3)
                                                .multilineTextAlignment(.leading)
                                            HStack(spacing: PISpacing.s8) {
                                                PIStatusPill(
                                                    text: memory.enabled ? "已启用" : "已停用",
                                                    tone: memory.enabled ? .success : .neutral
                                                )
                                                if !memory.source.isEmpty {
                                                    Text(memory.source)
                                                        .font(PIFont.metaSmall)
                                                        .foregroundStyle(PIColor.text3)
                                                        .lineLimit(1)
                                                }
                                            }
                                        }
                                        Spacer(minLength: PISpacing.s8)
                                    }
                                    if index < entries.count - 1 {
                                        PIRowDivider()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("长期记忆")
        .toolbar {
            if !allMemories.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("新增记忆", systemImage: "plus", action: addMemory)
                }
            }
        }
    }

    private func addMemory() { store.open(.memory(nil, "", "")) }
}

struct WorkspaceMemoryEditor: View {
    @Environment(WorkspaceStore.self) private var store
    let memory: WorkspaceBoard.Memory?
    let source: String
    @State private var scope: String
    @State private var target: String
    @State private var text: String
    @State private var enabled: Bool
    @State private var confirming = false

    init(memory: WorkspaceBoard.Memory?, text: String, source: String) {
        self.memory = memory
        self.source = source
        _text = State(initialValue: memory?.text ?? text)
        _scope = State(initialValue: memory?.scope ?? (source.isEmpty ? "personal" : "project"))
        _enabled = State(initialValue: memory?.enabled ?? true)
        _target = State(initialValue: memory?.target ?? "")
    }

    private var canSave: Bool {
        !store.blocked && !text.workspaceTrimmed.isEmpty && text.utf16.count <= 2048 &&
        !((scope == "bot" || scope == "topic") && target.isEmpty)
    }

    var body: some View {
        let count = text.utf16.count
        WorkspacePage {
            PIFormField(label: "记忆内容 · \(count)/2048", error: count > 2048 ? "请将内容精简至 2048 个字符以内。" : nil) {
                TextField("需要记住的内容（请勿填写密钥或敏感信息）", text: $text, axis: .vertical)
                    .lineLimit(5...14)
            }

            PIGroup {
                WorkspaceToggleRow(title: "启用", isOn: $enabled, showsDivider: true)
                PIPickerRow(
                    title: "范围",
                    selection: $scope,
                    showsDivider: scope == "bot" || scope == "topic"
                ) {
                    ForEach(["personal", "bot", "topic", "project"], id: \.self) {
                        Text(audience[$0] ?? "").tag($0)
                    }
                }
                .onChange(of: scope) { _, _ in target = "" }

                if scope == "bot" || scope == "topic" {
                    PIPickerRow(title: "对象", selection: $target, showsDivider: false) {
                        Text("请选择").tag("")
                        if scope == "bot" {
                            ForEach(store.board?.bots ?? []) { Text($0.name).tag($0.id) }
                        } else {
                            ForEach(store.board?.topics ?? []) { Text($0.name).tag($0.id) }
                        }
                    }
                }
            }

            if let memory {
                WorkspaceDeleteGroup(name: "记忆", id: memory.id, target: "memory")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                PIPrimaryButton(title: "确认保存记忆", isEnabled: canSave) {
                    confirming = true
                }
            }
        }
        .navigationTitle(memory == nil ? "新增记忆" : "编辑记忆")
        .confirmationDialog("保存到“\(audience[scope] ?? "")”？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认保存") {
                var c = WorkspaceCommand(.memory, id: memory?.id)
                c.text = text.workspaceTrimmed
                c.scope = scope
                c.target = target
                c.enabled = enabled
                c.source = memory?.source ?? (source.isEmpty ? "手动添加" : "经用户选取 · \(source.prefix(8))")
                Task { if await store.apply(c) != nil { store.back() } }
            }
        }
    }
}

extension WorkspaceSchedule {
    var title: String {
        switch self {
        case .daily: "每天"
        case .weekdays: "工作日（周一至周五）"
        case .weekly: "每周"
        case .interval: "固定间隔"
        }
    }

    var shortTitle: String {
        switch self {
        case .daily: "每天"
        case .weekdays: "工作日"
        case .weekly: "每周"
        case .interval: "固定间隔"
        }
    }
}

extension WorkspacePolicyLabel {
    static func routinePermission(_ policy: WorkspaceToolPolicy, approval: WorkspaceApprovalMode,
                                  delivery: WorkspaceDeliveryMode) -> String {
        if delivery == .proposal && policy.allowsCodeChanges { return "仅使用只读工具，不修改文件或执行命令。" }
        if policy == .coding {
            return approval == .ask ? "写文件或执行命令时需你审批，离线期间等待可能超时。" : "自动写文件和运行命令，修改立即生效。"
        }
        return toolPolicy(policy).hint
    }
}

extension WorkspaceBoard.Routine {
    var nextFireLabel: String {
        let date = Date(timeIntervalSince1970: Double(nextAt) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: timeZone) ?? .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    var cadenceLabel: String {
        if let schedule, schedule != .interval { return schedule.shortTitle }
        if intervalMinutes >= 1440 && intervalMinutes % 1440 == 0 { return "每 \(intervalMinutes / 1440) 天" }
        if intervalMinutes >= 60 && intervalMinutes % 60 == 0 { return "每 \(intervalMinutes / 60) 小时" }
        return "每 \(intervalMinutes) 分钟"
    }

    var compactFireHeadline: String {
        let date = Date(timeIntervalSince1970: Double(nextAt) / 1000)
        let zone = TimeZone(identifier: timeZone) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "zh_CN")
        timeFmt.timeZone = zone
        timeFmt.dateFormat = "HH:mm"
        let prefix = enabled ? "下次 " : "原定 "
        if calendar.isDateInToday(date) {
            return prefix + "今天 " + timeFmt.string(from: date)
        }
        if calendar.isDateInTomorrow(date) {
            return prefix + "明天 " + timeFmt.string(from: date)
        }
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "zh_CN")
        dateFmt.timeZone = zone
        dateFmt.dateFormat = "MM-dd HH:mm"
        return prefix + dateFmt.string(from: date)
    }
}

/// 分组内紧凑提醒状态行（取代原先裸浮在两张分组卡外的多段说明文案）。
struct WorkspaceRoutineNotificationRow: View {
    @Environment(WorkspaceStore.self) private var store
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey) private var updatesEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey) private var explained = false
    @State private var status: LocalNotificationAuthorizationStatus = .notDetermined
    var showsDivider: Bool = false

    var body: some View {
        Group {
            if store.remoteRemindersEnabled {
                PIListRow(
                    title: "离线推送",
                    value: "Bark 已开启",
                    icon: "bell.badge.fill",
                    iconTint: PIColor.success,
                    isReadOnly: true,
                    showsDivider: showsDivider
                )
            } else if status == .denied {
                PIListRow(
                    title: "系统通知已关闭",
                    subtitle: "请在 iOS 设置中允许通知，或在设置中配置 Bark",
                    icon: "bell.slash",
                    iconTint: PIColor.warning,
                    isReadOnly: true,
                    showsDivider: showsDivider
                )
            } else if updatesEnabled != true || status == .notDetermined {
                PIListRow(
                    title: "开启本机提醒",
                    subtitle: "离线推送可在「设置 → 任务提醒」配置 Bark",
                    icon: "bell.badge",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: showsDivider
                ) {
                    explained = true
                    updatesEnabled = true
                    Task {
                        await LocalNotificationCoordinator.shared.requestAuthorization()
                        status = await LocalNotificationCoordinator.shared.authorizationStatus()
                    }
                }
            } else {
                PIListRow(
                    title: "本机提醒已开启",
                    subtitle: "离线推送可在「设置 → 任务提醒」配置 Bark",
                    icon: "bell",
                    iconTint: PIColor.text2,
                    isReadOnly: true,
                    showsDivider: showsDivider
                )
            }
        }
        .task { status = await LocalNotificationCoordinator.shared.authorizationStatus() }
    }
}

struct WorkspaceRoutines: View {
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        let routines = store.board?.routines ?? []
        WorkspacePage {
            if routines.isEmpty {
                PIEmptyState(
                    title: "还没有例行任务",
                    actionTitle: "新增例行任务",
                    action: addRoutine,
                    icon: "calendar"
                )
            } else {
                PIGroup("计划列表 · \(routines.count)") {
                    ForEach(Array(routines.enumerated()), id: \.element.id) { index, routine in
                        let grant = store.board?.delegations.first(where: { $0.id == routine.id })
                        VStack(spacing: 0) {
                            WorkspaceLink(route: .delegation(routine.id)) {
                                PIRowIcon(systemName: "calendar", tint: routine.enabled ? PIColor.accent : PIColor.text3)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: PISpacing.s8) {
                                        Text(routine.name).piRowTitle()
                                            .lineLimit(1)
                                        Spacer(minLength: PISpacing.s4)
                                        PIStatusPill(
                                            text: routine.enabled ? routine.cadenceLabel : "已停用",
                                            tone: routine.enabled ? .accent : .neutral
                                        )
                                    }
                                    if routine.enabled {
                                        Text("\(routine.plan.isSolo ? (routine.plan.members.first?.name ?? "助手") + " · " : "")\(routine.compactFireHeadline)")
                                            .piCaption()
                                            .lineLimit(1)
                                    } else {
                                        Text(routine.issue ?? (routine.plan.isSolo ? "\(routine.plan.members.first?.name ?? "助手") · 私聊" : "固定团队"))
                                            .piCaption(PIColor.text3)
                                            .lineLimit(1)
                                    }
                                    if let grant {
                                        PIStatusPill(text: "已委托 · 剩余 \(grant.remaining) 次", icon: "clock", tone: .warning)
                                    }
                                }
                            }
                            if index < routines.count - 1 {
                                PIRowDivider(leadingInset: 52)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("例行任务")
        .toolbar {
            if !routines.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("新增例行任务", systemImage: "plus", action: addRoutine)
                }
            }
        }
    }

    private func addRoutine() {
        store.open(.compose(.init(routine: true, dispatch: store.supportsSoloRoutines ? "direct" : nil)))
    }
}

extension WorkspaceBoard.Plan {
    var routineBudget: WorkspaceBoard.TaskBudget {
        .init(maxRequests: maxRequests, maxTokens: maxTokens, maxSeconds: maxSeconds,
              maxRepairs: maxRepairs, unlimitedRepairs: unlimitedRepairs == true)
    }

    var taskModels: [WorkspaceTaskModel] {
        modelMembers.map { WorkspaceTaskModel($0, providerId: providerId, baseUrl: baseUrl, modelId: modelId) }
    }

    var compactBudgetSummary: String {
        let req = maxRequests == 0 ? "请求不限" : "\(maxRequests)次"
        let tok = maxTokens == 0 ? "Token不限" : PIFormat.compactTokens(maxTokens)
        let dur: String = {
            if maxSeconds == 0 { return "时长不限" }
            if maxSeconds >= 60 && maxSeconds % 60 == 0 { return "\(maxSeconds / 60)m" }
            return "\(maxSeconds)s"
        }()
        let rep = unlimitedRepairs == true ? "返工不限" : "返工\(maxRepairs)"
        return "\(req) · \(tok) · \(dur) · \(rep)"
    }
}

struct WorkspaceDelegation: View {
    @Environment(WorkspaceStore.self) private var store
    let id: String
    @State private var minutes = 60
    @State private var count = 1
    @State private var configExpanded = false
    @State private var pendingSheet: PendingSheet?

    private enum PendingSheet: Identifiable {
        case runNow(WorkspaceBoard)
        case enableSolo(WorkspaceBoard)
        case delegateTeam(WorkspaceBoard)

        var id: String {
            switch self {
            case .runNow: "runNow"
            case .enableSolo: "enableSolo"
            case .delegateTeam: "delegateTeam"
            }
        }
    }

    var body: some View {
        if let item = store.board?.routines.first(where: { $0.id == id }) {
            let grant = store.board?.delegations.first(where: { $0.id == id })
            let latestRun = store.board?.runs
                .filter { $0.routineId == item.id }
                .max { $0.createdAt < $1.createdAt }
            let latestSoloMessage = item.plan.isSolo
                ? store.board?.topics.first(where: { $0.id == item.plan.topicId })?.messages
                    .last(where: { $0.routineRunId != nil })
                : nil

            WorkspacePage {
                heroCard(item, grant: grant)
                detailsCard(item, grant: grant, latestRun: latestRun, latestSoloMessage: latestSoloMessage)

                if !item.plan.isSolo && item.enabled && (grant == nil || !item.plan.path.isEmpty) {
                    authorizationSection(item)
                }

                WorkspaceDeleteGroup(
                    name: "例行任务",
                    id: id,
                    target: "routine",
                    detail: item.plan.isSolo ? "停止定时和手动执行，保留已发送的私聊消息和任务记录。" : "同时撤销委托并停止本计划的手动执行，保留任务记录。"
                )
            }
            .navigationTitle(item.name)
            .sheet(item: $pendingSheet) { sheet in
                if let model = confirmationModel(for: sheet, fallback: item) {
                    PIConfirmationSheet(
                        model: model,
                        onCancel: { pendingSheet = nil },
                        onConfirm: {
                            let target = sheet
                            pendingSheet = nil
                            confirm(target)
                        }
                    )
                }
            }
            .toolbar {
                if store.supportsRoutineEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("编辑") { store.open(.editRoutine(id)) }
                            .disabled(store.blocked)
                            .accessibilityIdentifier("workspace.routine.edit")
                    }
                }
            }
        } else {
            WorkspacePage {
                PIEmptyState(title: "例行任务已移除", icon: "calendar")
                    .padding(.top, PISpacing.s32)
            }
        }
    }

    // MARK: - 顶部焦点卡（极简）

    private func heroCard(_ item: WorkspaceBoard.Routine, grant: WorkspaceBoard.Delegation?) -> some View {
        let active = store.board?.runs.first { $0.routineId == item.id && store.effectiveRun($0).active }
        let modelIssue = item.plan.taskModels.compactMap { $0.issue(in: store.providers) }.first
        let showsZone = item.timeZone != TimeZone.current.identifier

        return PICard {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(item.enabled ? PIColor.success : PIColor.text3)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(item.enabled ? "定时已启用 · \(item.cadenceLabel)" : "已停用 · \(item.cadenceLabel)")
                        .piCaption(PIColor.text2)
                    Spacer(minLength: PISpacing.s4)
                    if showsZone {
                        Text(item.timeZone)
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text3)
                            .lineLimit(1)
                    }
                }

                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text(item.compactFireHeadline)
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text)
                    Text(item.plan.goal)
                        .piBody(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if let issue = item.issue {
                    PIInlineMessage(kind: .warning, text: issue)
                } else if let modelIssue {
                    PIInlineMessage(kind: .warning, text: modelIssue)
                }

                HStack(spacing: PISpacing.s8) {
                    if let active {
                        PIPrimaryButton(title: "查看正在执行的任务", isEnabled: !store.blocked, identifier: "workspace.routine.running") {
                            store.open(.task(active.id))
                        }
                    } else if store.supportsRoutineRunNow {
                        PIPrimaryButton(
                            title: "立即执行一次",
                            isEnabled: !store.blocked && modelIssue == nil,
                            identifier: "workspace.routine.runNow"
                        ) {
                            if let board = store.board { pendingSheet = .runNow(board) }
                        }
                    }

                    toggleButton(item, grant: grant, modelIssue: modelIssue)
                }
            }
        }
    }

    @ViewBuilder
    private func toggleButton(_ item: WorkspaceBoard.Routine, grant: WorkspaceBoard.Delegation?, modelIssue: String?) -> some View {
        let hasPrimary = store.supportsRoutineRunNow || (store.board?.runs.contains { $0.routineId == item.id && store.effectiveRun($0).active } == true)
        if item.plan.isSolo {
            if item.enabled {
                compactToggleButton(
                    title: hasPrimary ? "暂停" : "暂停自动执行",
                    accessibilityLabel: "暂停自动执行",
                    isEnabled: !store.blocked,
                    fullWidth: !hasPrimary
                ) {
                    var command = WorkspaceCommand(.routineSettings, id: id)
                    command.enabled = false
                    Task { await store.apply(command) }
                }
            } else {
                let reauth = item.needsAuthorization == true
                compactToggleButton(
                    title: hasPrimary ? (reauth ? "重新授权" : "启用") : (reauth ? "重新授权并启用" : "启用自动执行"),
                    accessibilityLabel: reauth ? "重新授权并启用" : "启用自动执行",
                    isEnabled: !store.blocked && modelIssue == nil,
                    fullWidth: !hasPrimary
                ) {
                    if let board = store.board { pendingSheet = .enableSolo(board) }
                }
            }
        } else if item.enabled {
            compactToggleButton(
                title: hasPrimary ? "暂停" : (grant == nil ? "停用定时待办" : "停用并撤销委托"),
                accessibilityLabel: grant == nil ? "停用定时待办" : "停用并撤销委托",
                isEnabled: !store.blocked,
                fullWidth: !hasPrimary
            ) {
                Task { await store.apply(.init(.toggle, id: id)) }
            }
        } else {
            compactToggleButton(
                title: hasPrimary ? "启用" : "启用定时待办",
                accessibilityLabel: "启用定时待办",
                isEnabled: !store.blocked,
                fullWidth: !hasPrimary
            ) {
                Task { await store.apply(.init(.toggle, id: id)) }
            }
        }
    }

    private func compactToggleButton(
        title: String,
        accessibilityLabel: String,
        isEnabled: Bool,
        fullWidth: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PIHaptics.light()
            action()
        } label: {
            Text(title)
                .font(PIFont.button)
                .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
                .padding(.horizontal, PISpacing.s16)
                .frame(minWidth: fullWidth ? nil : 88, maxWidth: fullWidth ? .infinity : nil, minHeight: 48)
                .piGlassInputSurface(isInteractive: isEnabled, inset: true)
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("workspace.routine.toggle")
    }

    // MARK: - 统一精简信息卡（交付 + 通知 + 折叠配置）

    @ViewBuilder
    private func detailsCard(
        _ item: WorkspaceBoard.Routine,
        grant: WorkspaceBoard.Delegation?,
        latestRun: WorkspaceBoard.Run?,
        latestSoloMessage: WorkspaceBoard.Message?
    ) -> some View {
        let policy = item.plan.toolPolicy ?? .readOnly
        let policyMeta = WorkspacePolicyLabel.toolPolicy(policy)
        let ownerName = item.plan.isSolo ? (item.plan.members.first?.name ?? "助手") : (store.board?.teams.first { $0.id == item.plan.teamId }?.name ?? "固定团队")
        let configSummary = store.usesLegacyWorkspace ? ownerName : "\(ownerName) · \(policyMeta.shortTitle)"

        PIGroup {
            if item.plan.isSolo {
                let latestSubtitle: String? = {
                    if let msg = latestSoloMessage {
                        let time = Date(timeIntervalSince1970: Double(msg.at) / 1000).formatted(date: .omitted, time: .shortened)
                        return msg.routineFailed == true ? "上次 \(time) 执行失败" : "上次 \(time) 已送达"
                    }
                    if let run = latestRun {
                        return "最近一次 · \(store.effectiveRun(run).stateTitle)"
                    }
                    return nil
                }()
                PIListRow(
                    title: "私聊",
                    subtitle: latestSubtitle,
                    value: ownerName,
                    showsChevron: true,
                    showsDivider: true
                ) {
                    store.open(.topic(item.plan.topicId))
                }
                WorkspaceToggleRow(
                    title: "结果通知",
                    isOn: Binding(
                        get: { item.notifyOnResult != false },
                        set: { value in
                            var command = WorkspaceCommand(.routineSettings, id: id)
                            command.notifyOnResult = value
                            Task {
                                if value {
                                    await LocalNotificationCoordinator.shared.requestAuthorization()
                                }
                                await store.apply(command)
                            }
                        }
                    ),
                    showsDivider: true
                )
                .disabled(store.blocked)
                .accessibilityIdentifier("workspace.routine.notify")
            } else if let latestRun {
                let effective = store.effectiveRun(latestRun)
                PIListRow(
                    title: "最近执行",
                    value: effective.stateTitle,
                    showsChevron: true,
                    showsDivider: true
                ) {
                    store.open(.task(effective.id))
                }
            }

            DisclosureGroup(isExpanded: $configExpanded) {
                VStack(spacing: 0) {
                    PIRowDivider(leadingInset: 0, trailingInset: 0)
                    WorkspaceTaskModelRows(
                        models: item.plan.taskModels,
                        providers: store.providers,
                        showsTrailingDivider: true,
                        showsBaseURL: false
                    )
                    WorkspaceKeyValueRow(title: item.enabled ? "下次触发" : "计划时间", value: item.nextFireLabel, isMonospaced: true)
                    WorkspaceKeyValueRow(title: "执行时区", value: item.timeZone, isMonospaced: true)
                    WorkspaceKeyValueRow(
                        title: item.schedule == .interval || item.schedule == nil ? "固定间隔" : "重复",
                        value: item.schedule == .interval || item.schedule == nil ? "\(item.intervalMinutes) 分钟" : (item.schedule?.title ?? "")
                    )
                    if !store.usesLegacyWorkspace {
                        WorkspaceKeyValueRow(title: "工具权限", value: policyMeta.title)
                        if policy.allowsCodeChanges {
                            let direct = item.plan.deliveryMode != .proposal
                            WorkspaceKeyValueRow(title: "项目操作", value: direct ? "允许直接修改" : "仅读取项目")
                            if direct {
                                let approval = policy == .fullAccess ? WorkspaceApprovalMode.auto : item.plan.approvalMode ?? .ask
                                WorkspaceKeyValueRow(title: "审批方式", value: WorkspacePolicyLabel.approvalMode(approval).title)
                            }
                        }
                    }
                    if !item.plan.criteria.isEmpty {
                        ForEach(Array(item.plan.criteria.enumerated()), id: \.offset) { _, rule in
                            WorkspaceCriterionRow(raw: rule, showsDivider: true)
                        }
                    }
                    WorkspaceKeyValueRow(title: "单次预算", value: item.plan.compactBudgetSummary, isMonospaced: true, showsDivider: !item.plan.path.isEmpty)
                    if !item.plan.path.isEmpty {
                        WorkspaceKeyValueRow(title: "交付文件", value: item.plan.path, isMonospaced: true, showsDivider: false)
                    }
                }
                .padding(.top, PISpacing.s8)
            } label: {
                HStack(spacing: PISpacing.s8) {
                    Text("执行配置").piRowTitle()
                    Spacer(minLength: PISpacing.s8)
                    Text(configSummary)
                        .font(PIFont.caption)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                }
                .frame(minHeight: PIMetrics.minHitTarget)
            }
            .piRowInsets(vertical: PISpacing.s8)
            .accessibilityIdentifier("workspace.routine.configDetails")
        }

        if !item.plan.isSolo, item.enabled, let grant, item.plan.path.isEmpty {
            activeGrant(grant)
        }
    }

    // MARK: - 结构化确认弹窗

    private func confirmationModel(for sheet: PendingSheet, fallback: WorkspaceBoard.Routine) -> PIConfirmationSheetModel? {
        switch sheet {
        case .runNow(let snapshot):
            let item = snapshot.routines.first(where: { $0.id == id }) ?? fallback
            let plan = item.plan
            let policy = plan.toolPolicy ?? .readOnly
            let isFullAccess = policy == .fullAccess && plan.deliveryMode != .proposal
            let policyMeta = WorkspacePolicyLabel.toolPolicy(policy)
            let scheduleValue = item.enabled ? "不影响下次（\(item.nextFireLabel)）" : "定时计划保持暂停"
            let targetValue = plan.isSolo ? "\(plan.members.first?.name ?? "助手") · 私聊" : "团队交付并人工验收（不扣委托）"
            let warning: String? = {
                if isFullAccess || (policy == .coding && plan.deliveryMode != .proposal) {
                    return WorkspacePolicyLabel.routinePermission(policy, approval: plan.approvalMode ?? .ask, delivery: plan.deliveryMode ?? .direct)
                }
                if !plan.path.isEmpty {
                    return "涉及文件「\(plan.path)」，若文件存在其内容将发送至模型。"
                }
                return nil
            }()
            return PIConfirmationSheetModel(
                id: "runNow",
                title: "立即执行一次",
                subtitle: item.name,
                facts: [
                    PIConfirmationFact(label: "结果去向", value: targetValue),
                    PIConfirmationFact(label: "原定时计划", value: scheduleValue),
                    PIConfirmationFact(label: "工具权限", value: policyMeta.title, pillTone: isFullAccess ? .danger : nil),
                    PIConfirmationFact(label: "单次预算", value: plan.compactBudgetSummary, isMonospaced: true),
                ],
                warning: warning,
                warningKind: isFullAccess ? .danger : .warning,
                footnote: "使用本机当前授权执行，可能产生模型费用。",
                confirmTitle: "确认执行",
                confirmIdentifier: "workspace.routine.confirmRunNow"
            )
        case .enableSolo(let snapshot):
            let item = snapshot.routines.first(where: { $0.id == id }) ?? fallback
            let plan = item.plan
            let policy = plan.toolPolicy ?? .readOnly
            let isFullAccess = policy == .fullAccess && plan.deliveryMode != .proposal
            let policyMeta = WorkspacePolicyLabel.toolPolicy(policy)
            let warning: String? = (isFullAccess || (policy == .coding && plan.deliveryMode != .proposal))
                ? WorkspacePolicyLabel.routinePermission(policy, approval: plan.approvalMode ?? .ask, delivery: plan.deliveryMode ?? .direct)
                : nil
            return PIConfirmationSheetModel(
                id: "enableSolo",
                title: "启用自动执行",
                subtitle: item.name,
                facts: [
                    PIConfirmationFact(label: "定时计划", value: "\(item.cadenceLabel) · \(item.nextFireLabel)"),
                    PIConfirmationFact(label: "执行时区", value: item.timeZone, isMonospaced: true),
                    PIConfirmationFact(label: "工具权限", value: policyMeta.title, pillTone: isFullAccess ? .danger : nil),
                    PIConfirmationFact(label: "单次预算", value: plan.compactBudgetSummary, isMonospaced: true),
                ],
                warning: warning,
                warningKind: isFullAccess ? .danger : .warning,
                footnote: "手机离线时也会按计划执行并可能产生费用；模型密钥仅保留在主机内存中，重启后需重新授权。",
                confirmTitle: "确认启用",
                confirmIdentifier: "workspace.routine.confirmEnable"
            )
        case .delegateTeam(let snapshot):
            let item = snapshot.routines.first(where: { $0.id == id }) ?? fallback
            let plan = item.plan
            let policy = plan.toolPolicy ?? .readOnly
            let isFullAccess = policy == .fullAccess && plan.deliveryMode != .proposal
            let policyMeta = WorkspacePolicyLabel.toolPolicy(policy)
            return PIConfirmationSheetModel(
                id: "delegateTeam",
                title: "限时委托主机",
                subtitle: "\(item.name) · \(minutes) 分钟 / 最多 \(count) 次",
                facts: [
                    PIConfirmationFact(label: "定时计划", value: "\(item.cadenceLabel) · \(item.nextFireLabel)"),
                    PIConfirmationFact(label: "工具权限", value: policyMeta.title, pillTone: isFullAccess ? .danger : nil),
                    PIConfirmationFact(label: "单次预算", value: plan.compactBudgetSummary, isMonospaced: true),
                ],
                warning: isFullAccess ? "完全权限 · 离线时也可读写项目外文件和自动执行命令。" : nil,
                warningKind: .danger,
                footnote: "到期、撤销或主机重启后停止执行，文稿仍由你验收。手机离线时可能产生模型费用。",
                confirmTitle: "确认授权",
                confirmIdentifier: "workspace.routine.confirmDelegate"
            )
        }
    }

    private func confirm(_ sheet: PendingSheet) {
        switch sheet {
        case .runNow(let snapshot):
            Task { await store.runRoutineNow(id, snapshot: snapshot) }
        case .enableSolo(let snapshot):
            var command = WorkspaceCommand(.routineSettings, id: id)
            command.enabled = true
            Task { await store.apply(command, snapshot: snapshot) }
        case .delegateTeam(let snapshot):
            var c = WorkspaceCommand(.delegate, id: id)
            c.minutes = minutes
            c.count = count
            Task { await store.apply(c, snapshot: snapshot) }
        }
    }

    private func activeGrant(_ grant: WorkspaceBoard.Delegation) -> some View {
        PIGroup("限时委托生效中") {
            PIKeyValueRow(
                title: "到期时间",
                value: Date(timeIntervalSince1970: Double(grant.until) / 1000).formatted(date: .abbreviated, time: .shortened)
            )
            PIKeyValueRow(title: "剩余次数", value: "\(grant.remaining) 次")
            PIDangerRow(title: "立即撤销并暂停委托中的任务", isEnabled: !store.blocked) {
                Task { await store.apply(.init(.revoke, id: id)) }
            }
        }
    }

    @ViewBuilder
    private func authorizationSection(_ item: WorkspaceBoard.Routine) -> some View {
        if !item.plan.path.isEmpty {
            PIInlineMessage(kind: .info, text: "涉及项目文件，仅生成待办，不支持无人值守委托。")
        } else {
            let issue = item.plan.taskModels.compactMap { $0.issue(in: store.providers) }.first
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("限时委托主机") {
                    PIPickerRow(title: "有效期", selection: $minutes, showsDivider: true) {
                        Text("30 分钟").tag(30)
                        Text("1 小时").tag(60)
                        Text("6 小时").tag(360)
                        Text("24 小时").tag(1440)
                    }
                    PIFormRow(verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
                        Stepper(value: $count, in: 1...10) {
                            HStack(spacing: PISpacing.s8) {
                                Text("最多代跑").piRowTitle()
                                Text("\(count) 次")
                                    .font(PIFont.captionStrong)
                                    .monospacedDigit()
                                    .foregroundStyle(PIColor.accent)
                            }
                        }
                    }
                    PIFormRow(showsDivider: false) {
                        VStack(alignment: .leading, spacing: PISpacing.s12) {
                            if Double(item.nextAt) >= Date.now.timeIntervalSince1970 * 1000 + Double(minutes * 60000) {
                                PIInlineMessage(kind: .warning, text: "下次触发晚于委托到期时间，请在临近触发时再授权。")
                            }
                            if let issue { PIInlineMessage(kind: .warning, text: issue + "此计划已保存创建时的成员模型，必要时请重新创建计划。") }
                            PIPrimaryButton(title: "限时委托主机", isEnabled: !store.blocked && issue == nil) {
                                if let board = store.board { pendingSheet = .delegateTeam(board) }
                            }
                        }
                    }
                }
                if item.plan.toolPolicy == .fullAccess && item.plan.deliveryMode != .proposal {
                    PIInlineMessage(kind: .warning, text: WorkspacePolicyLabel.toolPolicy(.fullAccess).hint)
                }
            }
        }
    }
}
