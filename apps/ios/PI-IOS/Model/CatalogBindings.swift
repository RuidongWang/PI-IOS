import Foundation
import Observation

struct CatalogBindingKey: Hashable {
    let hostID: UUID
    let id: String
}

struct IndexedBindings<Record> {
    private let key: (Record) -> CatalogBindingKey
    private var offsets: [CatalogBindingKey: Int] = [:]
    private(set) var values: [Record] = []

    init(key: @escaping (Record) -> CatalogBindingKey) {
        self.key = key
    }

    mutating func replace(with records: [Record]) {
        values = records
        offsets = Dictionary(records.indices.lazy.map { [key] in (key(records[$0]), $0) },
                             uniquingKeysWith: { first, _ in first })
    }

    mutating func append(_ record: Record) {
        let id = key(record)
        if offsets[id] == nil { offsets[id] = values.count }
        values.append(record)
    }

    func index(hostID: UUID, id: String) -> Int? {
        offsets[CatalogBindingKey(hostID: hostID, id: id)]
    }

    subscript(_ index: Int) -> Record {
        get { values[index] }
        set {
            precondition(key(newValue) == key(values[index]))
            values[index] = newValue
        }
    }
}

@MainActor
@Observable
final class CatalogBindings {
    var projects = IndexedBindings<StoredProjectBinding> { CatalogBindingKey(hostID: $0.hostID, id: $0.projectID) }
    var sessions = IndexedBindings<StoredSessionBinding> { CatalogBindingKey(hostID: $0.hostID, id: $0.sessionID) }
}
