import Foundation

public struct HistoryStressRun {
    public let trials: [HistoryStressTrial]

    public init(defaultCases: Int = 64, casesKey: String = "PI_STRESS_CASES") throws {
        let environment = ProcessInfo.processInfo.environment
        func number(_ key: String, fallback: UInt64, range: ClosedRange<UInt64>) throws -> UInt64 {
            guard let raw = environment[key] else { return fallback }
            guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = UInt64(raw), range.contains(value) else {
                throw NSError(domain: "HistoryStressRun", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "\(key) must be a decimal integer in \(range)"
                ])
            }
            return value
        }
        precondition((1...10_000).contains(defaultCases))
        let seed = try number("PI_STRESS_SEED", fallback: 20261201, range: 0...UInt64(UInt32.max))
        let count = try number(casesKey, fallback: UInt64(defaultCases), range: 1...10_000)
        trials = (0..<Int(count)).map { HistoryStressTrial(seed: seed, index: $0) }
    }
}

public struct HistoryStressTrial: Sendable {
    public let seed: UInt64
    public let index: Int
    public var label: String { "PI_STRESS_SEED=\(seed) trial=\(index)" }

    public var random: HistoryStressRandom {
        HistoryStressRandom(state: (seed << 32) | UInt64(index))
    }
}

public struct HistoryStressRandom: RandomNumberGenerator, Sendable {
    fileprivate var state: UInt64

    public mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xbf58476d1ce4e5b9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94d049bb133111eb
        return mixed ^ (mixed >> 31)
    }

    public mutating func int(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    public mutating func pick<Value>(_ values: [Value]) -> Value {
        precondition(!values.isEmpty)
        return values[int(in: 0...(values.count - 1))]
    }

    public mutating func bool() -> Bool { next() & 1 == 1 }
}
