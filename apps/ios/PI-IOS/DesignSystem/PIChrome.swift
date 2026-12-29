import SwiftUI

/// 语义胶囊徽标：全 App 统一的状态与计数表达（quiet-v2）。
///
/// 状态色只落在这里和图标上，不染正文大段文字；所有前景色/柔底色组合均满足 WCAG AA ≥ 4.5:1。
enum PIPillTone {
    case neutral
    case accent
    case success
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return PIColor.text2
        case .accent: return PIColor.accent
        case .success: return PIColor.success
        case .warning: return PIColor.warning
        case .danger: return PIColor.danger
        }
    }

    var background: Color {
        switch self {
        case .neutral: return PIColor.surface2
        case .accent: return PIColor.accentSoft
        case .success: return PIColor.successSoft
        case .warning: return PIColor.warningSoft
        case .danger: return PIColor.dangerSoft
        }
    }
}

struct PIStatusPill: View {
    let text: String
    var icon: String? = nil
    var tone: PIPillTone = .neutral
    var showsDot: Bool = false
    var showsSpinner: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tone.foreground)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                    .accessibilityHidden(true)
            } else if showsDot {
                Circle()
                    .fill(tone.foreground)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(PIFont.metaSmall.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tone.foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tone.background, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// 吸底操作栏：统一的毛玻璃底 + 顶部发丝线，与项目浏览器、任务报告页一致。
struct PIBottomActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            content()
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s12)
        .padding(.bottom, PISpacing.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PIColor.separator.opacity(0.65))
                .frame(height: PIMetrics.hairline)
        }
    }
}

/// 轻量分段切换器：跟随四套配色方案与明暗模式，支持角标计数。
struct PISegmentedItem<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var badge: Int = 0
    var id: Value { value }
}

struct PISegmentedControl<Value: Hashable>: View {
    let items: [PISegmentedItem<Value>]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var colorScheme

    private var trackColor: Color {
        colorScheme == .dark ? PIColor.surface : PIColor.surface2
    }

    private var thumbColor: Color {
        colorScheme == .dark ? PIColor.surface3 : PIColor.surface
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                Button {
                    guard selection != item.value else { return }
                    PIHaptics.selection()
                    withAnimation(PIMotion.quick) {
                        selection = item.value
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(PIFont.captionStrong)
                            .foregroundStyle(isSelected ? PIColor.text : PIColor.text2)
                            .lineLimit(1)
                        if item.badge > 0 {
                            Text(item.badge > 99 ? "99+" : "\(item.badge)")
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(PIColor.warning)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(PIColor.warningSoft, in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 34)
                    .padding(.horizontal, PISpacing.s8)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                                .fill(thumbColor)
                                .shadow(color: PIColor.floatingShadow.opacity(0.55), radius: 3, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityLabel(item.badge > 0 ? "\(item.title)，\(item.badge) 项待处理" : item.title)
            }
        }
        .padding(3)
        .background(
            trackColor,
            in: RoundedRectangle(cornerRadius: PIRadius.control + 3, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.control + 3, style: .continuous)
                .strokeBorder(PIColor.separator.opacity(0.65), lineWidth: PIMetrics.hairline)
        )
        .accessibilityElement(children: .contain)
    }
}
