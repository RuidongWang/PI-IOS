import SwiftUI
import PIiOSCore

private let audience = ["project": "项目共享", "personal": "仅私聊", "bot": "指定助手的私聊", "topic": "指定讨论"]

struct WorkspaceMemories: View {
    @EnvironmentObject private var store: WorkspaceStore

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
            WorkspaceFieldNote(text: "每次请求最多参考最近 12 条匹配的记忆。停用或删除不会撤回已发出的内容。")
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
    @EnvironmentObject private var store: WorkspaceStore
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
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIFormField(label: "记忆内容 · \(count)/2048", error: count > 2048 ? "请将内容精简至 2048 个字符以内。" : nil) {
                    TextField("需要记住的内容", text: $text, axis: .vertical)
                        .lineLimit(5...14)
                }
                WorkspaceFieldNote(text: "请删去密钥和敏感信息。")
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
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
                WorkspaceFieldNote(
                    text: scope == "project"
                        ? "此项目的私聊、群聊和团队任务都可以读取它。"
                        : "记忆仅在选定范围内可用，不会跨主机或跨项目。"
                )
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

struct WorkspaceRoutines: View {
    @EnvironmentObject private var store: WorkspaceStore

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
                                PIRowIcon(systemName: "calendar", tint: routine.enabled ? PIColor.accent : PIColor.text2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(routine.name).piRowTitle()
                                        .lineLimit(1)
                                    if routine.enabled {
                                        Text("下次：" + Date(timeIntervalSince1970: Double(routine.nextAt) / 1000).formatted(date: .abbreviated, time: .shortened)).piCaption()
                                    } else {
                                        Text("已停用").piCaption(PIColor.text3)
                                    }
                                    if let grant {
                                        PIStatusPill(text: "已委托 · 剩余 \(grant.remaining) 次", icon: "clock", tone: .warning)
                                    }
                                }
                                Spacer(minLength: PISpacing.s8)
                            }
                            if index < routines.count - 1 {
                                PIRowDivider(leadingInset: 52)
                            }
                        }
                    }
                }
            }
            WorkspaceFieldNote(text: "主机按固定间隔创建待办，单独授权后才会执行。手机离线时可能收不到通知。")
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

    private func addRoutine() { store.open(.compose(.init(routine: true))) }
}

extension WorkspaceBoard.Plan {
    var taskModels: [WorkspaceTaskModel] {
        modelMembers.map { WorkspaceTaskModel($0, providerId: providerId, baseUrl: baseUrl, modelId: modelId) }
    }
}

struct WorkspaceDelegation: View {
    @EnvironmentObject private var store: WorkspaceStore
    let id: String
    @State private var minutes = 60
    @State private var count = 1
    @State private var confirming: WorkspaceBoard?

    var body: some View {
        if let item = store.board?.routines.first(where: { $0.id == id }) {
            let grant = store.board?.delegations.first(where: { $0.id == id })
            WorkspacePage {
                PICard {
                    PIStatusPill(text: item.enabled ? "定时已启用" : "已停用",
                                 icon: item.enabled ? "calendar.badge.checkmark" : "pause.circle",
                                 tone: item.enabled ? .success : .neutral)
                    Text(item.plan.goal)
                        .font(PIFont.display)
                        .foregroundStyle(PIColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if item.enabled {
                        PISecondaryButton(title: grant == nil ? "停用定时待办" : "停用并撤销委托", isEnabled: !store.blocked) {
                            Task { await store.apply(.init(.toggle, id: id)) }
                        }
                    } else {
                        PIPrimaryButton(title: "启用定时待办", isEnabled: !store.blocked) {
                            Task { await store.apply(.init(.toggle, id: id)) }
                        }
                    }
                }

                if item.enabled, let grant, item.plan.path.isEmpty {
                    activeGrant(grant)
                }

                PIGroup("定时规则") {
                    WorkspaceKeyValueRow(
                        title: "下次触发",
                        value: Date(timeIntervalSince1970: Double(item.nextAt) / 1000).formatted(date: .abbreviated, time: .shortened),
                        showsDivider: true
                    )
                    WorkspaceKeyValueRow(title: "创建时区", value: item.timeZone, isMonospaced: true, showsDivider: true)
                    WorkspaceKeyValueRow(title: "固定间隔", value: "\(item.intervalMinutes) 分钟", showsDivider: false)
                }

                if !item.plan.criteria.isEmpty {
                    PIGroup("验收条件 · \(item.plan.criteria.count)") {
                        ForEach(Array(item.plan.criteria.enumerated()), id: \.offset) { index, rule in
                            WorkspaceCriterionRow(raw: rule, showsDivider: index < item.plan.criteria.count - 1)
                        }
                    }
                }

                PIGroup("单次执行配置") {
                    WorkspaceTaskModelRows(models: item.plan.taskModels, providers: store.providers)
                    WorkspaceKeyValueRow(title: "模型请求", value: WorkspaceBudgetText.requests(item.plan.maxRequests))
                    WorkspaceKeyValueRow(title: "Token", value: WorkspaceTokenBudget.limit(item.plan.maxTokens))
                    WorkspaceKeyValueRow(title: "执行时长", value: WorkspaceBudgetText.duration(item.plan.maxSeconds))
                    WorkspaceKeyValueRow(title: "返工", value: WorkspaceBudgetText.repairs(item.plan.maxRepairs, unlimited: item.plan.unlimitedRepairs == true),
                                         showsDivider: !item.plan.path.isEmpty)
                    if !item.plan.path.isEmpty {
                        WorkspaceKeyValueRow(title: "文件", value: item.plan.path, isMonospaced: true, showsDivider: false)
                    }
                }

                if item.enabled && (grant == nil || !item.plan.path.isEmpty) {
                    authorizationSection(item)
                }

                WorkspaceDeleteGroup(
                    name: "例行任务",
                    id: id,
                    target: "routine",
                    detail: "同时撤销委托，保留已有的团队任务。"
                )
            }
            .navigationTitle(item.name)
        } else {
            WorkspacePage {
                PIEmptyState(title: "例行任务已移除", icon: "calendar")
                    .padding(.top, PISpacing.s32)
            }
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
            PIInlineMessage(kind: .info, text: "涉及项目文件，仅生成待办，不允许无人值守执行。")
        } else {
            let issue = item.plan.taskModels.compactMap { $0.issue(in: store.providers) }.first
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("限时委托主机（默认不代跑）") {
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
                                confirming = store.board
                            }
                        }
                    }
                }
                WorkspaceFieldNote(text: "主机临时使用以上模型服务的密钥，仅用于此计划。到期、撤销或主机重启后停止派发。文稿仍由你验收。")
            }
            .confirmationDialog("授权 \(minutes) 分钟，最多 \(count) 次？",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { snapshot in
                Button("确认授权") {
                    var c = WorkspaceCommand(.delegate, id: id)
                    c.minutes = minutes
                    c.count = count
                    Task { await store.apply(c, snapshot: snapshot) }
                }
            } message: { _ in
                let services = WorkspaceTaskModel.serviceSummary(item.plan.taskModels, providers: store.providers)
                let limits = WorkspaceBudgetText.limits(requests: item.plan.maxRequests, tokens: item.plan.maxTokens,
                                                        seconds: item.plan.maxSeconds, repairs: item.plan.maxRepairs,
                                                        unlimitedRepairs: item.plan.unlimitedRepairs == true)
                let total = item.plan.maxRequests > 0 && count > 1 ? "合计最多 \(item.plan.maxRequests * count) 次模型请求。" : ""
                Text("\(services)\n每次任务\(limits)。\(total)委托到期或撤销后会停止执行。手机离线时仍可能产生模型费用。")
            }
        }
    }
}
