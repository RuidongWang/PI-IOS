import XCTest
import CryptoKit
import NIOSSH

@testable import PIiOSNet

/// spec E6 的密钥矩阵：ed25519 / ecdsa(P-256/384/521) / rsa，且可带 passphrase。
///
/// fixture 全部由 `ssh-keygen` 临时生成（`Tests/PIiOSNetTests/Fixtures/`），
/// 因此这里断言的是「与 OpenSSH 自己的输出一致」——私钥能被解析、公钥与 `.pub` 逐字节相同。
final class SSHPrivateKeyParserTests: XCTestCase {
    private let passphrase = SSHFixture.passphrase

    // MARK: 未加密私钥

    func testKeyMetadataAndPublicBytesMatchOpenSSHAcrossSupportedFormats() {
        for fixture in [
            "ed25519_none.key", "ecdsa256_none.key", "ecdsa384_none.key", "ecdsa521_none.key",
            "rsa2048_none.key", "rsa3072_none.key",
        ] {
            XCTAssertNoThrow(try assertParses(fixture, passphrase: nil), fixture)
        }

        do {
            let original = try SSHFixture.text("rsa2048_none.key")
            let rsa = try SSHPrivateKeyParser.parse(openSSHPrivateKey: original)
            let fields = try RSAFields(openSSHPrivateKey: original)
            let der = try NIOSSHRSAPrivateKey(openSSHModulus: fields.modulus, publicExponent: fields.publicExponent, privateExponent: fields.privateExponent, coefficient: fields.coefficient, prime1: fields.prime1, prime2: fields.prime2).pkcs1DER
            let pem = "-----BEGIN " + "RSA PRIVATE KEY-----\n" + der.base64EncodedString(options: .lineLength64Characters) + "\n-----END " + "RSA PRIVATE KEY-----"
            XCTAssertEqual(String(openSSHPublicKey: try SSHPrivateKeyParser.parse(openSSHPrivateKey: pem).publicKey), String(openSSHPublicKey: rsa.publicKey))
            XCTAssertFalse(try SSHPrivateKeyParser.requiresPassphrase(openSSHPrivateKey: pem))
        } catch {
            XCTFail("TraditionalRSAPEMMatchesOpenSSHPublicKey: \(error)")
        }

        for fixture in ["ed25519_pass.key", "ecdsa256_pass.key", "rsa2048_pass.key"] {
            XCTAssertNoThrow(try assertParses(fixture, passphrase: passphrase), fixture)
        }

        let cases: [(fixture: String, type: String, displayName: String?, bits: Int?, encrypted: Bool)] = [
            ("rsa2048_pass.key", "ssh-rsa", "RSA", nil, true),
            ("ecdsa384_none.key", "ecdsa-sha2-nistp384", nil, 384, false),
        ]
        for (fixture, type, displayName, bits, encrypted) in cases {
            do {
                let text = try SSHFixture.text(fixture)
                let info = try SSHPrivateKeyParser.info(openSSHPrivateKey: text)
                XCTAssertEqual(info.isEncrypted, encrypted, fixture)
                XCTAssertEqual(info.keyType, type, fixture)
                if let displayName { XCTAssertEqual(info.displayName, displayName, fixture) }
                if let bits { XCTAssertEqual(info.bits, bits, fixture) }
                XCTAssertEqual(try SSHPrivateKeyParser.requiresPassphrase(openSSHPrivateKey: text), encrypted, fixture)
            } catch {
                XCTFail("\(fixture): \(error)")
            }
        }
    }

    // MARK: 带口令私钥（bcrypt_pbkdf + AES-CTR）

    func testEncryptedKeysDistinguishMissingAndIncorrectPassphrases() throws {
        do {
            let text = try SSHFixture.text("ed25519_pass.key")
            XCTAssertThrowsError(try SSHPrivateKeyParser.parse(openSSHPrivateKey: text)) { error in
                XCTAssertEqual(error as? SSHPrivateKeyError, .passphraseRequired)
            }
        } catch {
            XCTFail("EncryptedKeyWithoutPassphraseIsReportedAsRequiringOne: \(error)")
        }

        let text = try SSHFixture.text("rsa2048_pass.key")
        XCTAssertThrowsError(
            try SSHPrivateKeyParser.parse(openSSHPrivateKey: text, passphrase: "definitely-not-it")
        ) { error in
            XCTAssertEqual(error as? SSHPrivateKeyError, .wrongPassphrase)
            // 错误文案不得包含口令或密钥内容（AC-G2）。
            XCTAssertFalse((error as? CustomStringConvertible)?.description.contains("definitely-not-it") ?? false)
        }
    }

    // MARK: 明确拒绝的格式（附修复命令）

    func testUnsupportedFormatsCiphersAndMalformedCheckIntsGiveSpecificErrors() {
        checkUnsupportedPrivateKeyFormatsProvideConversionHints()
        XCTAssertNoThrow(try checkUnsupportedCipherIsReportedWithReencryptCommand())
        XCTAssertNoThrow(try checkMismatchedCheckIntOnUnencryptedKeyIsRejected())
    }

    private func checkUnsupportedPrivateKeyFormatsProvideConversionHints() {
        let pem = "-----BEGIN " + "PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n"
        let ppk = "PuTTY-User-Key-File-3: ssh-rsa\nEncryption: none\n"
        for (label, text, hint) in [("PEM", pem, "ssh-keygen"), ("PuTTY", ppk, "PPK")] {
            XCTAssertThrowsError(try SSHPrivateKeyParser.parse(openSSHPrivateKey: text), label) { error in
                guard let error = error as? SSHPrivateKeyError, case .unsupportedFormat = error else {
                    return XCTFail("\(label): 应为 unsupportedFormat，实际是 \(error)")
                }
                XCTAssertTrue(error.description.contains(hint), label)
            }
        }
    }

    private func checkUnsupportedCipherIsReportedWithReencryptCommand() throws {
        // 手工拼一个声明 chacha20-poly1305@openssh.com 的容器：解析必须在解密前就明确拒绝。
        let text = makeContainer(
            cipherName: "chacha20-poly1305@openssh.com",
            kdfName: "bcrypt",
            privateSection: Data(repeating: 7, count: 64)
        )
        XCTAssertThrowsError(
            try SSHPrivateKeyParser.parse(openSSHPrivateKey: text, passphrase: passphrase)
        ) { error in
            guard case .unsupportedCipher(let name) = error as? SSHPrivateKeyError else {
                return XCTFail("应为 unsupportedCipher，实际是 \(error)")
            }
            XCTAssertEqual(name, "chacha20-poly1305@openssh.com")
            XCTAssertTrue(
                (error as? CustomStringConvertible)?.description.contains("ssh-keygen -p") ?? false
            )
        }
    }

    private func checkMismatchedCheckIntOnUnencryptedKeyIsRejected() throws {
        let key = Curve25519.Signing.PrivateKey()
        var privateSection = SSHContainerWriter()
        privateSection.appendUInt32(0x1111_1111)
        privateSection.appendUInt32(0x2222_2222)  // 两个 checkint 不一致
        privateSection.appendString("ssh-ed25519")
        privateSection.appendString(Data(key.publicKey.rawRepresentation))
        privateSection.appendString(
            Data(key.rawRepresentation) + Data(key.publicKey.rawRepresentation)
        )
        privateSection.appendString("")
        privateSection.appendPadding()

        var publicBlob = SSHContainerWriter()
        publicBlob.appendString("ssh-ed25519")
        publicBlob.appendString(Data(key.publicKey.rawRepresentation))

        let text = makeContainer(
            cipherName: "none",
            kdfName: "none",
            keyCount: 1,
            publicBlob: publicBlob.data,
            privateSection: privateSection.data
        )
        XCTAssertThrowsError(try SSHPrivateKeyParser.parse(openSSHPrivateKey: text)) { error in
            guard case .malformed = error as? SSHPrivateKeyError else {
                return XCTFail("应为 malformed，实际是 \(error)")
            }
        }
    }

    // MARK: 辅助

    private func assertParses(
        _ fixture: String,
        passphrase: String?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let name = String(fixture.dropLast(".key".count))
        let text = try SSHFixture.text(fixture)
        let expected = try SSHFixture.publicKeyLine(name)
        let parsedLine = try SSHPrivateKeyParser.publicKeyLine(
            openSSHPrivateKey: text,
            passphrase: passphrase
        )
        XCTAssertEqual(parsedLine, expected, fixture, file: file, line: line)

        // 解析出的私钥必须能给出同一个公钥（NIOSSH 侧的序列化路径）。
        let key = try SSHPrivateKeyParser.parse(openSSHPrivateKey: text, passphrase: passphrase)
        XCTAssertEqual(
            String(openSSHPublicKey: key.publicKey),
            expected,
            fixture,
            file: file,
            line: line
        )
    }

    private func makeContainer(
        cipherName: String,
        kdfName: String,
        keyCount: UInt32 = 1,
        publicBlob: Data = Data("placeholder".utf8),
        privateSection: Data
    ) -> String {
        var outer = SSHContainerWriter()
        outer.appendRaw(Data("openssh-key-v1\u{0}".utf8))
        outer.appendString(cipherName)
        outer.appendString(kdfName)
        if kdfName == "bcrypt" {
            var kdf = SSHContainerWriter()
            kdf.appendString(Data(repeating: 0xAB, count: 16))  // salt
            kdf.appendUInt32(16)  // rounds
            outer.appendString(kdf.data)
        } else {
            outer.appendString("")
        }
        outer.appendUInt32(keyCount)
        outer.appendString(publicBlob)
        outer.appendString(privateSection)

        let begin = "-----BEGIN " + "OPENSSH PRIVATE KEY-----"
        let end = "-----END " + "OPENSSH PRIVATE KEY-----"
        let base64 = outer.data.base64EncodedString(options: [.lineLength64Characters])
        return "\(begin)\n\(base64)\n\(end)\n"
    }
}

/// 与被测解析器独立的手写 writer：按 RFC 4251 的 `string`/`uint32` 布局拼字节。
struct SSHContainerWriter {
    private(set) var data = Data()

    mutating func appendRaw(_ bytes: Data) { data.append(bytes) }

    mutating func appendUInt32(_ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    mutating func appendString(_ value: String) { appendString(Data(value.utf8)) }

    mutating func appendString(_ bytes: Data) {
        appendUInt32(UInt32(bytes.count))
        data.append(bytes)
    }

    /// OpenSSH 私有段按 1,2,3… 补齐到 8 字节对齐。
    mutating func appendPadding() {
        var next: UInt8 = 1
        while data.count % 8 != 0 {
            data.append(next)
            next &+= 1
        }
    }
}
