import XCTest

/// Record a thrown error at the scenario's call site without skipping its siblings.
public func assertAsyncNoThrow(
    _ check: () async throws -> Void,
    file: StaticString = #filePath, line: UInt = #line
) async {
    do {
        try await check()
    } catch {
        XCTFail("Unexpected error: \(error)", file: file, line: line)
    }
}
