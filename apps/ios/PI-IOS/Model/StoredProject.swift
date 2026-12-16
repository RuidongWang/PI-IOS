import Foundation

enum StoredEntitySource: String, Codable, Equatable {
    case local
    case upstream
}

/// Local metadata for a server project.
///
/// `project/list` only guarantees an id and label. The directory path comes from
/// the client's `project/browse` selection, while the display name is a local
/// presentation choice as required by the project naming flow.
struct StoredProjectBinding: Codable, Equatable, Identifiable {
    var hostID: UUID
    var projectID: String
    var path: String?
    var name: String
    var source: StoredEntitySource = .local
    var isArchived = false
    var isDeleted = false
    var createdAt = Date()
    var updatedAt = Date()

    var id: String { "\(hostID.uuidString):\(projectID)" }
}

extension StoredProjectBinding {
    /// Older projects may have only an update date; use it for both timestamps.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try container.decode(UUID.self, forKey: .hostID)
        projectID = try container.decode(String.self, forKey: .projectID)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        name = try container.decode(String.self, forKey: .name)
        source = try container.decodeIfPresent(StoredEntitySource.self, forKey: .source) ?? .local
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? updatedAt
    }
}

struct StoredSessionBinding: Codable, Equatable, Identifiable {
    var hostID: UUID
    var sessionID: String
    var projectID: String?
    var titleOverride: String?
    var sealedTitle: String?
    var syncedTitleRevision: Int?
    var messageCount: Int?
    var source: StoredEntitySource = .local
    var isArchived = false
    var isPinned = false
    var pinOrder: Int?
    var lastOpenedAt: Date?
    var lastActivityAt = Date()
    var lastKnownRevision: Int?
    var isUnread = false
    var isDeleted = false
    var updatedAt = Date()

    var id: String { "\(hostID.uuidString):\(sessionID)" }

    /// A deleted session must lose every user-visible/derived field in one place.
    mutating func markDeleted(now: Date = Date()) {
        isDeleted = true
        isArchived = true
        titleOverride = nil
        sealedTitle = nil
        syncedTitleRevision = nil
        messageCount = nil
        lastOpenedAt = nil
        lastKnownRevision = nil
        lastActivityAt = .distantPast
        isUnread = false
        isPinned = false
        pinOrder = nil
        updatedAt = now
    }
}
