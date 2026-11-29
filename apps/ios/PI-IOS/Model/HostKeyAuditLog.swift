import Foundation
import PIiOSNet

/// 主机指纹审计日志（AC-02.3）：只记指纹与时间，不含任何凭证。
enum HostKeyAuditLog {
    private static let ioQueue = DispatchQueue(label: "dev.piios.hostkey-audit", qos: .utility)
    private static var fileURL: URL? {
        SessionCacheStore.defaultURL()?
            .deletingLastPathComponent()
            .appendingPathComponent("hostkey-audit-v1.json")
    }

    static func append(_ event: HostKeyAuditEvent) {
        guard let fileURL else { return }
        append(event, to: fileURL)
    }

    static func append(_ event: HostKeyAuditEvent, to fileURL: URL) {
        ioQueue.sync {
            var events: [HostKeyAuditEvent] = []
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode([HostKeyAuditEvent].self, from: data) {
                events = decoded
            }
            events.append(event)
            if let data = try? JSONEncoder().encode(events.suffix(200).map { $0 }) {
                try? ProtectedFile.write(data, to: fileURL)
            }
        }
    }
}
