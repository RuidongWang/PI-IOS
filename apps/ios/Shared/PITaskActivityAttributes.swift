import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// 主 App 与 PI-IOSLiveActivity Widget Extension 共享的实时活动数据结构。
struct PITaskActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case running
        case awaitingApproval
        case completed
        case failed
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        var statusLabel: String
        var toolCount: Int
        var approvalToolName: String?
        var updatedAt: Date
    }

    var sessionID: String
    var sessionTitle: String
    var hostName: String
    var projectName: String?
    var startedAt: Date
}
#endif
