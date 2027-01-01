import SwiftUI
import PIiOSCore

struct SkillsScreen: View {
    @Environment(ConnectionModel.self) private var connection

    /// 列表的「五种现实」：idle / loading / loaded / failed(+旧数据)。
    /// 只有 `.loaded([])` 才允许画空态；断线与失败保留上一次成功的数据。
    @State private var skills: ContentState<[RACPV2Skill]> = .idle
    /// 删除失败：用户动作的回执，按 §5.1 用 alert 确认。
    @State private var deleteError: String?
    @State private var sourceType = "git"
    @State private var sourceValue = ""
    @State private var subdir = ""
    @State private var ref = ""
    @State private var refType: SkillInstallRequest.ReferenceType?
    @State private var replace = false
    /// 契约 §4：破坏性确认统一请求；被删对象随请求带在 payload 里。
    @State private var pendingDeleteRequest: PIDestructiveRequest?
    /// 安装阶段（U08）：区分「未受理 / 正在安装 / 已安装但列表没刷新 / 安装失败」。
    @State private var install = SkillInstallMachine()
    @State private var installedRequest: SkillInstallRequest?

    var body: some View {
        SettingsPage(title: "全局 Skill") {
            // quiet-v2：页面顶部不再放任何错误。列表状态画在列表里，
            // 安装失败/部分成功画在「安装 Skill」按钮旁。
            installedSection
            sourceSection
        }
        .task(id: connection.state.isOnline) {
            guard connection.state.isOnline else {
                // 断线：把已取到的列表降级为 stale，而不是清成「没有」。
                skills.markStale(reason: "连接服务器后可查看和安装 Skill。")
                if !install.phase.isSubmitting && !install.phase.isInstalledPendingListRefresh {
                    install = SkillInstallMachine()
                }
                return
            }
            await refreshList()
        }
        .refreshable { await refreshList() }
        // 删除失败是「需要被确认的一次结果」，用 alert；列表状态不走弹窗。
        .piMessageAlert(title: "删除未完成", message: $deleteError)
        // 契约 §4：与另外七类破坏性确认同一形态（标题点名对象 + 一行后果）。
        .piDestructiveConfirmation(request: $pendingDeleteRequest) { request in
            if let skill = request.payload as? RACPV2Skill { Task { await delete(skill) } }
        }
    }

    // MARK: - 已安装

    private var installedSection: some View {
        PIGroup("已安装") {
            PIContentList(
                state: skills, emptyTitle: "还没有全局 Skill", identifier: "skills",
                isOnline: connection.state.isOnline, reload: refreshList, rows: installedRows
            )
        }
    }

    /// 成功读到的行。
    @ViewBuilder
    private func installedRows(_ list: [RACPV2Skill]) -> some View {
        ForEach(Array(list.enumerated()), id: \.element.id) { index, skill in
            PIListRow(
                title: skill.name,
                subtitle: "\(skill.description) · \(skill.status)",
                icon: "puzzlepiece.extension",
                iconTint: PIColor.text2,
                showsChevron: false,
                showsDivider: index < list.count - 1
            ) {
                Button(role: .destructive) {
                    pendingDeleteRequest = PIDestructiveRequest(
                        id: "skills.delete",
                        title: "删除「\(skill.name)」？",
                        consequence: "PI-adaptor 上的安装副本会被删除。",
                        confirmTitle: "删除安装副本",
                        confirmIdentifier: "skills.delete.confirm",
                        cancelIdentifier: "skills.delete.cancel",
                        payload: skill
                    )
                } label: {
                    Text("删除")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.danger)
                        .frame(minHeight: PIMetrics.minHitTarget)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("skills.delete.\(skill.name)")
            }
        }
    }

    /// 安装成功、列表刷新失败时的就地提示（部分成功）。
    /// 归属「安装 Skill」按钮：是这次点按的回执，不是列表的加载失败。
    private func staleListNotice(_ message: String) -> some View {
        PIStatusBanner(
            kind: .warning, text: "已安装，列表未刷新", detail: message,
            actionTitle: connection.state.isOnline ? "重新读取列表" : nil,
            action: { Task { await refreshList() } },
            actionIdentifier: "skills.reloadStaleList", textIdentifier: "skills.installStale"
        )
    }

    // MARK: - 安装来源

    @ViewBuilder
    private var sourceSection: some View {
        let locked = install.phase.isSubmitting
        PIGroup("安装来源") {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                PISegmentedControl(
                    items: [
                        PISegmentedItem(value: "git", title: "公开 Git"),
                        PISegmentedItem(value: "directory", title: "服务器目录"),
                    ],
                    selection: $sourceType
                )
                .accessibilityIdentifier("skills.sourceType")
                PIFormField(label: sourceType == "git" ? "Git URL" : "服务器目录") {
                    TextField(
                        sourceType == "git" ? "https://github.com/…" : "/home/user/skills/demo",
                        text: $sourceValue
                    )
                    .piLiteralInput()
                    .accessibilityIdentifier("skills.sourceValue")
                }
                PIFormField(label: "子目录") {
                    TextField("skills/demo", text: $subdir)
                        .piLiteralInput()
                        .accessibilityIdentifier("skills.subdir")
                }
            }
            .piRowInsets()
            PIRowDivider()
            if sourceType == "git" {
                let refTypeDisplay: String = switch refType {
                case nil: "默认 / 自动"
                case .branch: "分支"
                case .tag: "标签"
                case .commit: "提交"
                }
                PIPickerRow(
                    title: "Git 引用类型",
                    selection: $refType,
                    displayValue: refTypeDisplay,
                    identifier: "skills.refType"
                ) {
                    Text("默认 / 自动").tag(nil as SkillInstallRequest.ReferenceType?)
                    Text("分支").tag(Optional(SkillInstallRequest.ReferenceType.branch))
                    Text("标签").tag(Optional(SkillInstallRequest.ReferenceType.tag))
                    Text("提交").tag(Optional(SkillInstallRequest.ReferenceType.commit))
                }
                PIFormRow {
                    PIFormField(label: "Git 引用") {
                        TextField(refType == .commit ? "完整提交哈希" : "main", text: $ref)
                            .piLiteralInput()
                            .accessibilityIdentifier("skills.ref")
                    }
                }
            }
            PIFormRow(showsDivider: false) {
                Toggle("同名覆盖", isOn: $replace)
                    .font(PIFont.listTitle)
                    .tint(PIColor.accent)
                    .accessibilityIdentifier("skills.replace")
            }
        }
        .disabled(locked)
        PIPrimaryButton(title: install.phase.buttonTitle, isEnabled: canInstall, identifier: "skills.install") {
            Task { await startInstall() }
        }
        if case let .failed(message) = install.phase {
            PIInlineMessage(kind: .danger, text: message)
                .accessibilityIdentifier("skills.error")
        }
        if case let .installedListStale(message) = install.phase {
            staleListNotice(message)
        }
    }

    /// 本次点击要提交的来源。安装开始前冻结一次，之后不再读实时输入。
    private var installRequest: SkillInstallRequest {
        SkillInstallRequest(
            sourceType: sourceType,
            location: sourceValue,
            subdir: subdir,
            reference: ref,
            referenceType: refType,
            replace: replace
        )
    }

    private var canInstall: Bool {
        connection.state.isOnline
            && install.canStartNewInstall
            && installRequest.isValid
    }

    // MARK: - 行为

    /// 读取已安装列表。返回失败文案（成功返回 `nil`）。
    ///
    /// 列表本身的失败已经写进 `skills` 状态（就地画在列表区）；
    /// 返回值只给「安装成功后的刷新失败」用——那属于安装按钮的部分成功回执，
    /// 不能被说成安装失败。
    /// 列表刷新结果必须区分「成功」「失败」「未执行（离线）」。之前离线也返回
    /// nil，调用方把 nil 当成功，安装成功后断网会误清空来源并丢失“已安装未刷新”
    /// 的部分成功提示。
    private enum ReloadOutcome {
        case success
        case failed(String)
        case notAttempted
    }

    private func reload() async -> ReloadOutcome {
        guard connection.state.isOnline else {
            // 没读到：降级为 stale，保留上次列表。
            skills.markStale(reason: "连接服务器后可查看和安装 Skill。")
            return .notAttempted
        }
        // 正在读：保留上一次成功的数据，刷新瞬间不闪成空列表。
        skills.beginLoading()
        let generation = connection.currentConnectionGeneration
        do {
            let list = try await connection.listAdaptorSkills()
            guard connection.state.isOnline, generation == connection.currentConnectionGeneration else {
                return .notAttempted
            }
            skills = .loaded(list)
            return .success
        } catch {
            guard connection.state.isOnline, generation == connection.currentConnectionGeneration else {
                return .notAttempted
            }
            let message = ConnectionErrorText.describe(error)
            // 失败不清空：有旧数据就降级成 stale，没有就画原因 + 重试。
            skills.markStale(reason: message)
            return .failed(message)
        }
    }

    private func startInstall() async {
        // 冻结提交值：await 之后只用这份快照，表单此刻再怎么改都不影响本次安装。
        let request = installRequest
        guard connection.state.isOnline, install.begin(request) else { return }
        installedRequest = nil
        let generation = connection.currentConnectionGeneration
        do {
            _ = try await connection.installAdaptorSkill(
                source: request.sourcePayload(),
                replace: request.replace
            )
            install.installSucceeded()
            installedRequest = request
            guard generation == connection.currentConnectionGeneration else {
                install.listRefreshFailed("请在连接服务器后刷新。")
                return
            }
            await refreshInstalledList(offlineMessage: "请在连接服务器后刷新。")
        } catch {
            // 失败原因随阶段一起就地显示在安装按钮旁（install.phase）。
            install.installFailed(ConnectionErrorText.describe(error))
        }
    }

    /// 下拉、重连和提示中的重试都只刷新列表，成功后才清掉本次已安装的来源。
    private func refreshList() async {
        guard !install.phase.isSubmitting else { return }
        if install.beginListRefreshRetry() {
            await refreshInstalledList(offlineMessage: "请在连接服务器后刷新。")
        } else {
            _ = await reload()
        }
    }

    private func refreshInstalledList(offlineMessage: String) async {
        switch await reload() {
        case .failed(let failure):
            install.listRefreshFailed(failure)
        case .notAttempted:
            install.listRefreshFailed(offlineMessage)
        case .success:
            if install.listRefreshSucceeded() {
                if installedRequest == installRequest { clearSourceFields() }
                installedRequest = nil
            }
        }
    }

    private func clearSourceFields() {
        sourceValue = ""
        subdir = ""
        ref = ""
        refType = nil
    }

    private func delete(_ skill: RACPV2Skill) async {
        do {
            try await connection.deleteAdaptorSkill(id: skill.id)
            await refreshList()
        } catch {
            deleteError = ConnectionErrorText.describe(error)
        }
    }
}
