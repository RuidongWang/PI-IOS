import Foundation
import PIiOSCore
import PIiOSNet

/// 主机指纹审计日志（AC-02.3）：只记指纹与时间，不含任何凭证。
enum HostKeyAuditLog {
    private static let maximumEvents = 200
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
        ioQueue.async {
            for attempt in 0..<2 {
                do {
                    var events: [HostKeyAuditEvent] = []
                    if let data = try? Data(contentsOf: fileURL),
                       let decoded = try? JSONDecoder().decode([HostKeyAuditEvent].self, from: data) {
                        events = decoded
                    }
                    events.append(event)
                    let data = try JSONEncoder().encode(events.suffix(maximumEvents).map { $0 })
                    try ProtectedFile.write(data, to: fileURL)
                    return
                } catch {
                    if attempt == 1 {
                        PILog.warn("Audit", "host key audit write failed; non-secret fixed event")
                    }
                }
            }
        }
    }

    static func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume()
            }
        }
    }
}
