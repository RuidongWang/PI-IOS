import SwiftUI
import PIiOSCore

/// Local, per-Host defaults applied each time persistent mode is enabled.
/// Does not alter running or already queued tasks.
struct PersistentDefaultsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    let host: HostRecord
    @State private var options: RACPPersistentOptions
    @State private var draft: TurnBudgetDraft
    @State private var criteria: String
    @State private var required: String
    @State private var baseline: PersistentDefaults
    @State private var saved = false
    @State private var saveFailed = false

    init(host: HostRecord) {
        self.host = host
        let stored = (host.persistentDefaults ?? PersistentDefaults()).normalized()
        _options = State(initialValue: stored.options)
        _draft = State(initialValue: TurnBudgetDraft(stored.budget))
        _criteria = State(initialValue: stored.acceptanceCriteria?.joined(separator: "\n") ?? "")
        _required = State(initialValue: stored.requiredText?.joined(separator: "\n") ?? "")
        _baseline = State(initialValue: stored)
    }

    private var autoPlan: Bool {
        connection.info.map { $0.supports(.persistentAutoPlan) } ?? true
    }

    private var allowsUnlimited: Bool {
        connection.info.map { $0.supports(.persistentUnlimitedBudget) } ?? true
    }

    private var parsed: PersistentDefaults {
        var value = PersistentDefaults(
            budget: draft.budget(persistent: true),
            plannerModelId: options.plannerModelId,
            review: options.review,
            reviewModelId: options.reviewModelId,
            textOnly: options.textOnly,
            nativeReasoning: options.nativeReasoning,
            adaptiveThinking: options.adaptiveThinking,
            acceptanceCriteria: PersistentAcceptanceValidation.lines(criteria),
            requiredText: PersistentAcceptanceValidation.lines(required)
        )
        if value.review == false { value.reviewModelId = nil }
        return value.normalized()
    }

    private var criteriaError: String? {
        PersistentAcceptanceValidation.errorMessage(for: parsed.acceptanceCriteria ?? [])
    }

    private var requiredError: String? {
        PersistentAcceptanceValidation.errorMessage(for: parsed.requiredText ?? [])
    }

    private var invalidCriteria: Bool {
        criteriaError != nil || requiredError != nil
    }

    private var invalidBudget: Bool {
        let budget = draft.budget(persistent: true)
        return budget?.isValid(persistent: true) == false
            || (budget?.hasUnlimitedLimit == true && !allowsUnlimited)
    }

    private var invalid: Bool { invalidCriteria || invalidBudget }

    private var dirty: Bool { parsed != baseline }

    private var canSave: Bool { !invalid && dirty }

    var body: some View {
        PIPage(spacing: PISpacing.s16) {
            Text("仅对「\(host.name)」开启持续模式时生效，每次开启自动带入；不会更改正在执行的任务。")
                .piMetadata()
                .fixedSize(horizontal: false, vertical: true)
            budget
            execution
            acceptance
            PIGroup {
                PIListRow(title: "恢复默认配置", icon: "arrow.counterclockwise", iconTint: PIColor.accent,
                          isEnabled: parsed != PersistentDefaults() || invalid, showsDivider: false) {
                    PIHaptics.selection()
                    options = RACPPersistentOptions()
                    draft = TurnBudgetDraft(nil)
                    criteria = ""
                    required = ""
                    saved = false
                    saveFailed = false
                }
                .accessibilityIdentifier("persistentDefaults.reset")
            }
            if saved {
                PIInlineMessage(kind: .success, text: "已保存，下次开启持续模式时会使用这些默认设置。")
                    .accessibilityIdentifier("persistentDefaults.saved")
            }
            if saveFailed {
                PIInlineMessage(kind: .warning, text: model.saveError ?? "未能保存设置，请确认当前服务器后重试。")
            }
        }
        .piDetailNavBar("持续模式默认设置")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                if invalidCriteria {
                    PIInlineMessage(kind: .danger, text: "每项最多 10 条，每条最多 480 个字符。")
                } else if invalidBudget {
                    PIInlineMessage(kind: .danger, text: allowsUnlimited
                        ? "请填写有效的预算上限。" : "当前服务器不支持不限预算，请改为默认或自定义上限。")
                }
                PIPrimaryButton(title: "保存默认设置", isEnabled: canSave,
                                identifier: "persistentDefaults.save", action: save)
            }
        }
        .onChange(of: parsed) { _, _ in
            saved = false
            saveFailed = false
        }
    }

    @ViewBuilder private var budget: some View {
        if connection.info?.supports(.turnBudget) != false {
            TurnBudgetFields(draft: $draft, persistent: true, allowsUnlimited: allowsUnlimited)
        }
    }

    private var execution: some View {
        PersistentExecutionFields(
            sectionTitle: "默认执行",
            helpIdentifier: "persistentDefaults.executionHelp",
            autoPlan: autoPlan,
            showsProviderScopeHelp: true,
            options: $options,
            modelGroups: model.currentModelGroups,
            showsGroupSections: true,
            plannerIdentifier: "persistentDefaults.plannerModel",
            reviewIdentifier: "persistentDefaults.reviewModel",
            showsNativeReasoning: true,
            showsAdaptiveThinking: true,
            nativeReasoningNote: "仅在选择支持该能力的模型时生效"
        )
    }

    private var acceptance: some View {
        PersistentAcceptanceFields(
            criteria: $criteria,
            required: $required,
            criteriaIdentifier: "persistentDefaults.criteria",
            requiredIdentifier: "persistentDefaults.required",
            criteriaError: criteriaError,
            requiredError: requiredError,
            showsReviewDisabledNote: options.review == false
        )
    }

    private func save() {
        guard canSave else { return }
        let value = parsed
        saved = false
        saveFailed = false
        if model.setPersistentDefaults(value, hostID: host.id) {
            baseline = value
            saved = true
        } else {
            saveFailed = true
        }
    }
}
