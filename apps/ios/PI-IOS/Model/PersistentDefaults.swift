import Foundation
import PIiOSCore

extension AppModel {
    func persistentDefaults(for hostID: UUID) -> PersistentDefaults? {
        hosts.first { $0.id == hostID }?.persistentDefaults
    }

    @discardableResult
    func setPersistentDefaults(_ defaults: PersistentDefaults?, hostID: UUID) -> Bool {
        guard currentHost?.id == hostID, let index = hosts.firstIndex(where: { $0.id == hostID }) else { return false }
        let normalized = defaults?.normalized()
        var updated = snapshot
        updated.hosts[index].persistentDefaults = normalized?.isEmpty == true ? nil : normalized
        guard persist(updated) else { return false }
        hosts = updated.hosts
        return true
    }

    /// Resolves stored defaults for the model currently selected in this session:
    /// the server only accepts planner/review models from the active provider and
    /// ignores native reasoning or unlimited limits the active model/host cannot use.
    func resolvedPersistentDefaults(for session: SessionController) -> (options: RACPPersistentOptions, budget: RACPTurnBudget?) {
        guard let stored = currentHost?.persistentDefaults else { return (RACPPersistentOptions(), nil) }
        return resolvedPersistentDefaults(stored, providerId: session.selectedProviderId, modelId: session.selectedModelId)
    }

    func resolvedPersistentDefaults(_ stored: PersistentDefaults,
                                    providerId: String?,
                                    modelId: String?) -> (options: RACPPersistentOptions, budget: RACPTurnBudget?) {
        var options = stored.options
        let provider = providerId.flatMap { id in
            currentModelProviders.first { $0.providerId == id }
        }
        if connection.info?.supports(.persistentAutoPlan) != true {
            options.plannerModelId = nil
        }
        if let provider {
            let modelIDs = Set(provider.models.map(\.id))
            if let value = options.plannerModelId, !modelIDs.contains(value) { options.plannerModelId = nil }
            if let value = options.reviewModelId, !modelIDs.contains(value) { options.reviewModelId = nil }
            if !provider.supportsNativePersistentReasoning(modelID: modelId) { options.nativeReasoning = nil }
        } else {
            options.plannerModelId = nil
            options.reviewModelId = nil
            options.nativeReasoning = nil
        }
        if options.review == false { options.reviewModelId = nil }
        var budget = stored.budget
        if let value = budget {
            if value.hasUnlimitedLimit && connection.info?.supports(.persistentUnlimitedBudget) != true {
                budget = value.ordinaryLimits
            }
            if let value = budget, !value.isValid(persistent: true) { budget = nil }
        }
        return (options, budget)
    }
}
