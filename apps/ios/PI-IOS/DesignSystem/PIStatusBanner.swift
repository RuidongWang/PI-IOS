import SwiftUI

enum PIStatusKind {
    case info
    case warning
    case danger
    case success

    var tint: Color {
        switch self {
        case .info: return PIColor.text2
        case .warning: return PIColor.warning
        case .danger: return PIColor.danger
        case .success: return PIColor.success
        }
    }

    var icon: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "exclamationmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    var softTint: Color {
        switch self {
        case .info: return PIColor.surface2
        case .warning: return PIColor.warningSoft
        case .danger: return PIColor.dangerSoft
        case .success: return PIColor.successSoft
        }
    }

    var pillTone: PIPillTone {
        switch self {
        case .info: return .neutral
        case .warning: return .warning
        case .danger: return .danger
        case .success: return .success
        }
    }
}

/// 状态和恢复操作共处一行。按钮始终单独可聚焦。
struct PIStatusBanner: View {
    let kind: PIStatusKind
    let text: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var actionIdentifier: String? = nil
    var textIdentifier: String? = nil
    var showsSpinner = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasAction: Bool { actionTitle != nil && action != nil }

    var body: some View {
        Group {
            if dynamicTypeSize >= .xxLarge, hasAction {
                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    message
                    actionButton
                }
            } else {
                HStack(spacing: PISpacing.s12) {
                    message
                    if hasAction { actionButton }
                }
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, hasAction ? PISpacing.s8 : PISpacing.s12)
        .background(kind.softTint, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var message: some View {
        HStack(alignment: .top, spacing: PISpacing.s8) {
            if showsSpinner {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Image(systemName: kind.icon)
                    .font(PIFont.captionStrong)
                    .foregroundStyle(kind.tint)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                Text(text).piCaptionStrong(PIColor.text)
                    .piOptionalIdentifier(textIdentifier)
                if let detail, !detail.isEmpty { Text(detail).piCaption() }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var actionButton: some View {
        if let actionTitle, let action {
            Button(action: action) {
                Text(actionTitle).piCaptionStrong(PIColor.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, PISpacing.s8)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .layoutPriority(1)
            .piOptionalIdentifier(actionIdentifier)
        }
    }
}

/// 空态只保留一个提示、可选说明和一个主操作。
struct PIEmptyState: View {
    let title: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var actionIdentifier: String? = nil
    var icon: String = "tray"

    var body: some View {
        VStack(spacing: PISpacing.s12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(PIColor.text2)
                .accessibilityHidden(true)
            VStack(spacing: PISpacing.s4) {
                Text(title).piRowTitle()
                if let detail, !detail.isEmpty { Text(detail).piCaption() }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                PIPrimaryButton(title: actionTitle, identifier: actionIdentifier, action: action)
                    .frame(maxWidth: 320)
                    .padding(.top, PISpacing.s4)
            }
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
