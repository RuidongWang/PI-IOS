import Foundation

enum LandingRule {
    static func initialRoot(hosts: [HostRecord], resumableSession: Bool = false) -> AppModel.Root {
        guard let current = hosts.first(where: { $0.isCurrent }) ?? hosts.first, current.pairedAt != nil else { return .settings }
        if resumableSession { return .conversation }
        return current.tunnelUpAt == nil ? .settings : .projects
    }
}
