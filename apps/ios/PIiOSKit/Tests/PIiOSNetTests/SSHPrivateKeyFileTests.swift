import XCTest
@testable import PIiOSNet

/// 私钥"按文件选择"的读取与校验：成功路径 + 取消/不可读/无效四类失败都要有可解释的结果。
final class SSHPrivateKeyFileTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    }

    private func fixture(_ name: String) -> URL {
        fixtures.appendingPathComponent(name)
    }

    // MARK: 成功

    func testKeySelectionAndParsingValidateContentsMetadataAndPassphrases() {
        XCTAssertNoThrow(try checkLoadsSupportedKeyFilesAndReportsTheirMetadata())
        checkMissingFileIsReportedAsUnreadable()
        checkFileSizeIsCheckedBeforeParsing()
        checkPublicKeyFileIsRejectedWithHint()
        checkUnsupportedPrivateKeyBytesAreRejected()
        checkPickerShowsAllFilesButRejectsDirectoriesWithGuidance()
        SSHPrivateKeyParserChecks().checkKeyMetadataAndPublicBytesMatchOpenSSHAcrossSupportedFormats()
        XCTAssertNoThrow(try SSHPrivateKeyParserChecks().checkEncryptedKeysDistinguishMissingAndIncorrectPassphrases())
        SSHPrivateKeyParserChecks().checkUnsupportedFormatsCiphersAndMalformedCheckIntsGiveSpecificErrors()
    }

    private func checkLoadsSupportedKeyFilesAndReportsTheirMetadata() throws {
        let source = fixture("ed25519_none.key")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pi-key-pick-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let renamed = directory.appendingPathComponent("server-prod.key")
        try FileManager.default.copyItem(at: source, to: renamed)
        let cases = [
            (source, "ssh-ed25519", false),
            (renamed, "ssh-ed25519", false),
            (fixture("ed25519_pass.key"), "ssh-ed25519", true),
            (fixture("rsa2048_none.key"), "ssh-rsa", false),
        ]
        for (url, keyType, isEncrypted) in cases {
            let label = url.lastPathComponent
            do {
                let file = try SSHPrivateKeyFileLoader.load(contentsOf: url)
                XCTAssertEqual(file.info.keyType, keyType, label)
                XCTAssertEqual(file.info.isEncrypted, isEncrypted, label)
                XCTAssertEqual(file.info.cipherName != "none", isEncrypted, label)
                XCTAssertEqual(file.fileName, label)
                XCTAssertTrue(file.text.contains("PRIVATE KEY-----"), label)
            } catch {
                XCTFail("\(label): \(error)")
            }
        }
    }

    // MARK: 失败：不可读 / 空 / 过大

    private func checkMissingFileIsReportedAsUnreadable() {
        let missing = fixtures.appendingPathComponent("definitely-not-here.key")
        XCTAssertThrowsError(try SSHPrivateKeyFileLoader.load(contentsOf: missing)) { error in
            guard case SSHPrivateKeyFileError.unreadable = error else {
                return XCTFail("应为 unreadable，实际 \(error)")
            }
            XCTAssertTrue((error as! SSHPrivateKeyFileError).description.contains("无法读取所选文件"))
        }
    }

    private func checkFileSizeIsCheckedBeforeParsing() {
        let big = Data(repeating: 0x41, count: SSHPrivateKeyFileLoader.maxBytes + 1)
        let cases: [(name: String, bytes: Data, expected: SSHPrivateKeyFileError)] = [
            ("empty.key", Data(), .empty),
            ("big.key", big, .tooLarge(bytes: big.count)),
        ]
        for (name, bytes, expected) in cases {
            XCTAssertThrowsError(try SSHPrivateKeyFileLoader.load(fileName: name, data: bytes), name) { error in
                XCTAssertEqual(error as? SSHPrivateKeyFileError, expected, name)
            }
        }
    }

    // MARK: 失败：选错文件类型

    private func checkPublicKeyFileIsRejectedWithHint() {
        XCTAssertThrowsError(try SSHPrivateKeyFileLoader.load(contentsOf: fixture("ed25519_none.key.pub"))) { error in
            guard case let SSHPrivateKeyFileError.unsupported(detail) = error else {
                return XCTFail("应为 unsupported，实际 \(error)")
            }
            XCTAssertTrue(detail.contains("公钥"), "要明确提示别选成 .pub：\(detail)")
        }
    }

    private func checkUnsupportedPrivateKeyBytesAreRejected() {
        let ppk = Data("PuTTY-User-Key-File-3: ssh-rsa\n".utf8)
        let binary = Data([0xFF, 0xFE, 0x00, 0x01])
        // 用拼接而不是字面量：避免把整段私钥块当成疑似敏感内容被工具改写。
        let begin = "-----BEGIN " + "OPENSSH PRIVATE KEY-----"
        let end = "-----END " + "OPENSSH PRIVATE KEY-----"
        let corrupted = Data("\(begin)\nAAAA\n\(end)\n".utf8)
        let cases: [(name: String, bytes: Data, hint: String?)] = [
            ("id.ppk", ppk, "ssh-keygen"), ("blob", binary, nil), ("broken.key", corrupted, nil),
        ]
        for (name, bytes, hint) in cases {
            XCTAssertThrowsError(try SSHPrivateKeyFileLoader.load(fileName: name, data: bytes), name) { error in
                guard case let SSHPrivateKeyFileError.unsupported(detail) = error else {
                    return XCTFail("\(name): 应为 unsupported，实际 \(error)")
                }
                if let hint { XCTAssertTrue(detail.contains(hint), name) }
            }
        }
    }
}
