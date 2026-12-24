import ActivityKit
import WidgetKit
import SwiftUI

/// 本地灵动岛与锁屏实时活动：零 3D、零粒子，纯 Apple 原生排版与系统托管计时器。
struct PITaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PITaskActivityAttributes.self) { context in
            lockScreenBanner(context: context)
                .widgetURL(deepLinkURL(for: context.attributes.sessionID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: iconName(for: context.state.phase))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accentColor(for: context.state.phase))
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
                    } else {
                        Text(context.state.statusLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accentColor(for: context.state.phase))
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
                            if context.state.toolCount > 0 {
                                Text("\(context.state.toolCount) 步")
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: iconName(for: context.state.phase))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor(for: context.state.phase))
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
                Image(systemName: iconName(for: context.state.phase))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor(for: context.state.phase))
            }
            .widgetURL(deepLinkURL(for: context.attributes.sessionID))
        }
    }

    private func lockScreenBanner(context: ActivityViewContext<PITaskActivityAttributes>) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(accentColor(for: context.state.phase).opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: iconName(for: context.state.phase))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentColor(for: context.state.phase))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(context.attributes.sessionTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(context.state.statusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accentColor(for: context.state.phase))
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
                Text("\(context.state.toolCount) 步")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .activityBackgroundTint(.black.opacity(0.78))
        .activitySystemActionForegroundColor(.white)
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
        case .running: .green
        case .awaitingApproval: .orange
        case .completed: .blue
        case .failed: .red
        }
    }

    private func deepLinkURL(for sessionID: String) -> URL? {
        let encoded = sessionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionID
        return URL(string: "pi-ios://live-activity/\(encoded)")
    }
}
