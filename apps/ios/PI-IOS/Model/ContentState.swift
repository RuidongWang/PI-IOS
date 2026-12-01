enum ContentState<Value> {
    case idle
    case loading(stale: Value?)
    case loaded(Value)
    case failed(reason: String, stale: Value?)

    /// 当前可画的数据（失败时是上一次成功的）。
    var value: Value? {
        switch self {
        case .idle, .failed(_, nil): return nil
        case .loading(let stale): return stale
        case let .loaded(value): return value
        case let .failed(_, stale): return stale
        }
    }

    mutating func beginLoading() {
        self = .loading(stale: value)
    }

    /// 断开连接时用：把已取到的数据降级为 stale，而不是清空。
    /// 清空会让「断线」变成「没有」。
    mutating func markStale(reason: String) {
        self = .failed(reason: reason, stale: value)
    }
}
