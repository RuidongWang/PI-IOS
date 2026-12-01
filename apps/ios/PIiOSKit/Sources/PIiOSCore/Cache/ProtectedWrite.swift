import Foundation

/// Files written by the cross-platform domain layer are protected on iOS;
/// macOS test hosts do not support the iOS data-protection write options.
enum ProtectedWrite {
    static var atomicOptions: Data.WritingOptions {
#if os(iOS)
        return [.atomic, .completeFileProtectionUnlessOpen]
#else
        return [.atomic]
#endif
    }
}
