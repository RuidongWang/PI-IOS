import SwiftUI
import UIKit

/// 结构化确认项：用于半屏确认 Sheet，替代 7–8 行纯文本系统 Alert（quiet-v2 R7）。
struct PIConfirmationFact: Identifiable, Sendable {
    let id: String
    let label: String
    let value: String
    var pillTone: PIPillTone? = nil
    var isMonospaced: Bool = false

    init(
        id: String? = nil,
        label: String,
        value: String,
        pillTone: PIPillTone? = nil,
        isMonospaced: Bool = false
    ) {
        self.id = id ?? label
        self.label = label
        self.value = value
        self.pillTone = pillTone
        self.isMonospaced = isMonospaced
    }
}

/// 结构化确认 Sheet 模型。
struct PIConfirmationSheetModel: Identifiable, Sendable {
    let id: String
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    var badgeTone: PIPillTone = .neutral
    let facts: [PIConfirmationFact]
    var warning: String? = nil
    var warningKind: PIStatusKind = .warning
    var footnote: String? = nil
    let confirmTitle: String
    var cancelTitle: String = "取消"
    var isDestructive: Bool = false
    var confirmIdentifier: String = "pi.confirmSheet.confirm"
    var cancelIdentifier: String = "pi.confirmSheet.cancel"
}

/// 全 App 统一结构化确认弹层：半屏键值核对表 + 风险单独高亮 + 明确取消/确认按钮。
struct PIConfirmationSheet: View {
    let model: PIConfirmationSheetModel
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        Text(model.title)
                            .font(PIFont.display)
                            .foregroundStyle(PIColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = model.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if !model.facts.isEmpty {
                        PIGroup {
                            ForEach(Array(model.facts.enumerated()), id: \.element.id) { index, fact in
                                factRow(fact, showsDivider: index < model.facts.count - 1)
                            }
                        }
                    }

                    if let warning = model.warning, !warning.isEmpty {
                        PIInlineMessage(kind: model.warningKind, text: warning)
                            .accessibilityIdentifier("pi.confirmSheet.warning")
                    }

                    if let footnote = model.footnote, !footnote.isEmpty {
                        Text(footnote)
                            .piCaption(PIColor.text3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, PISpacing.s4)
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s24)
                .padding(.bottom, PISpacing.s16)
            }
            .scrollBounceBehavior(.basedOnSize)

            PIBottomActionBar {
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: model.cancelTitle) {
                        PIHaptics.light()
                        onCancel()
                    }
                    .accessibilityIdentifier(model.cancelIdentifier)

                    if model.isDestructive {
                        Button {
                            PIHaptics.medium()
                            onConfirm()
                        } label: {
                            Text(model.confirmTitle)
                                .font(PIFont.button)
                        }
                        .buttonStyle(PIFilledButtonStyle(fill: PIColor.danger))
                        .accessibilityIdentifier(model.confirmIdentifier)
                    } else {
                        PIPrimaryButton(
                            title: model.confirmTitle,
                            identifier: model.confirmIdentifier
                        ) {
                            PIHaptics.medium()
                            onConfirm()
                        }
                    }
                }
            }
        }
        .piPageBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pi.confirmSheet")
    }

    private func factRow(_ fact: PIConfirmationFact, showsDivider: Bool) -> some View {
        PIFormRow(showsDivider: showsDivider, minHeight: PIMetrics.minHitTarget) {
            if let tone = fact.pillTone {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        Text(fact.label).piCaption(PIColor.text2)
                        PIStatusPill(text: fact.value, tone: tone)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: PISpacing.s12) {
                            Text(fact.label)
                                .piCaption(PIColor.text2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: PISpacing.s8)
                            PIStatusPill(text: fact.value, tone: tone)
                        }
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text(fact.label).piCaption(PIColor.text2)
                            PIStatusPill(text: fact.value, tone: tone)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                let valueFont = fact.isMonospaced ? PIFont.metaMono : PIFont.body.weight(.medium)
                let stacked = VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text(fact.label)
                        .piCaption(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(fact.value)
                        .font(valueFont)
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if dynamicTypeSize.isAccessibilitySize || fact.value.contains("\n") {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                            Text(fact.label)
                                .piCaption(PIColor.text2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: PISpacing.s12)
                            Text(fact.value)
                                .font(valueFont)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        stacked
                    }
                }
            }
        }
    }
}

/// 键盘工具栏「完成」按钮：方便数字键盘与多行输入快速收起键盘。
extension View {
    func piKeyboardDoneToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.accent)
            }
        }
    }
}
