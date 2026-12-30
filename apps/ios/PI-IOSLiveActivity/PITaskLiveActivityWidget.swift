import ActivityKit
import WidgetKit
import SwiftUI

/// 灵动岛和锁屏共享任务状态，运行时由系统维护计时。
struct PITaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PITaskActivityAttributes.self) { context in
            lockScreenBanner(context: context)
                .widgetURL(deepLinkURL(for: context.attributes.sessionID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        phaseIcon(context.state.phase)
                        Text(context.attributes.hostName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.phase == .running || context.state.phase == .awaitingApproval {
                        Text(context.attributes.startedAt, style: .timer)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                    } else if context.state.toolCount > 0 {
                        stepCount(context.state.toolCount)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.sessionTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text(context.state.statusLabel)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(accentColor(for: context.state.phase))
                            if let project = context.attributes.projectName, !project.isEmpty {
                                Text("· \(project)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            // 运行中标签已含步数，结束后步数在右上角显示。
                            if context.state.phase == .awaitingApproval, context.state.toolCount > 0 {
                                stepCount(context.state.toolCount)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                phaseIcon(context.state.phase)
            } compactTrailing: {
                if context.state.phase == .awaitingApproval {
                    Text("审批")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                } else if context.state.phase == .running {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .frame(maxWidth: 48)
                } else {
                    Image(systemName: context.state.phase == .completed ? "checkmark" : "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(accentColor(for: context.state.phase))
                }
            } minimal: {
                phaseIcon(context.state.phase)
            }
            .widgetURL(deepLinkURL(for: context.attributes.sessionID))
        }
    }

    private func lockScreenBanner(context: ActivityViewContext<PITaskActivityAttributes>) -> some View {
        HStack(spacing: 12) {
            phaseIcon(context.state.phase, font: .headline)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(context.attributes.sessionTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(context.state.statusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text("· \(context.attributes.hostName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if context.state.phase == .running || context.state.phase == .awaitingApproval {
                Text(context.attributes.startedAt, style: .timer)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
            } else if context.state.toolCount > 0 {
                stepCount(context.state.toolCount)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .activityBackgroundTint(Color(uiColor: .secondarySystemBackground))
        .activitySystemActionForegroundColor(.primary)
    }

    private func phaseIcon(_ phase: PITaskActivityAttributes.Phase, font: Font = .caption.weight(.semibold)) -> some View {
        Image(systemName: iconName(for: phase))
            .font(font)
            .foregroundStyle(accentColor(for: phase))
    }

    private func stepCount(_ count: Int) -> some View {
        Text("\(count) 步")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func iconName(for phase: PITaskActivityAttributes.Phase) -> String {
        switch phase {
        case .running: "bolt.fill"
        case .awaitingApproval: "hand.raised.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func accentColor(for phase: PITaskActivityAttributes.Phase) -> Color {
        switch phase {
        case .running: .blue
        case .awaitingApproval: .orange
        case .completed: .green
        case .failed: .red
        }
    }

    private func deepLinkURL(for sessionID: String) -> URL? {
        let encoded = sessionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionID
        return URL(string: "pi-ios://live-activity/\(encoded)")
    }
}
