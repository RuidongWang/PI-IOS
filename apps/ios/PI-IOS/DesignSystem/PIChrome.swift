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

struct PIHostBadge: View {
    let name: String
    var icon: String = "server.rack"
    var iconTint: Color = PIColor.text3
    var statusDot: Color? = nil
    var showsChevron = false

    var body: some View {
        HStack(spacing: 6) {
            if let statusDot {
                Circle()
                    .fill(statusDot)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
            }
            Text(name).piCaptionStrong(PIColor.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 168)
            if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PISpacing.s4)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct PIStatusPill: View {
    let text: String
    var icon: String? = nil
    var tone: PIPillTone = .neutral
    var showsDot: Bool = false
    var showsSpinner: Bool = false
    /// 设为有限宽度时允许长文本单行截断（如服务器名称）；默认保持完整单行不被邻近文本压碎。
    var maxWidth: CGFloat? = nil

    var body: some View {
        HStack(spacing: 5) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tone.foreground)
            } else if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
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
                .truncationMode(maxWidth == nil ? .tail : .middle)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .frame(maxWidth: maxWidth)
        .fixedSize(horizontal: maxWidth == nil, vertical: false)
        .background(tone.background, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// 吸底操作栏：统一的轻毛玻璃底 + 物理像素发丝线，与全 App 浮层、配置页与任务页一致。
struct PIBottomActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.displayScale) private var displayScale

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
                .frame(height: 1 / max(displayScale, 1))
        }
    }
}

/// 轻量分段切换器：统一胶囊液态玻璃形态，与 iOS 26/27 原生分段器保持同一视觉语言，支持角标计数。
struct PISegmentedItem<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var badge: Int = 0
    var identifier: String? = nil
    var id: Value { value }
}

struct PISegmentedControl<Value: Hashable>: View {
    let items: [PISegmentedItem<Value>]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var thumbColor: Color {
        if reduceTransparency { return PIColor.accentSoft }
        return colorScheme == .dark ? PIColor.surface3 : PIColor.surface
    }

    private func select(_ value: Value) {
        guard selection != value else { return }
        PIHaptics.selection()
        withAnimation(reduceMotion ? nil : PIMotion.quick) { selection = value }
    }

    var body: some View {
        let lineWidth = 1 / max(displayScale, 1)
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                Button {
                    select(item.value)
                } label: {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(PIFont.captionStrong)
                            .foregroundStyle(isSelected ? PIColor.accent : PIColor.text2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if item.badge > 0 {
                            Text(item.badge > 99 ? "99+" : "\(item.badge)")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(PIColor.warning)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(PIColor.warningSoft, in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .padding(.horizontal, PISpacing.s8)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(thumbColor)
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            PIColor.separator.opacity(colorScheme == .dark ? 0.45 : 0.65),
                                            lineWidth: lineWidth
                                        )
                                )
                                .padding(.vertical, 3)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .piOptionalIdentifier(item.identifier)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityLabel(item.badge > 0 ? "\(item.title)，\(item.badge) 项待处理" : item.title)
            }
        }
        .padding(.horizontal, 3)
        .accessibilityElement(children: .contain)
        .piGlassSurface(
            in: Capsule(),
            isInteractive: false,
            fallback: AnyShapeStyle(colorScheme == .dark ? PIColor.surface : PIColor.surface2),
            hairline: PIColor.separator.opacity(0.6)
        )
    }
}
