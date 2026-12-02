import XCTest
import NIOSSH

/// RSA 用户密钥 / 主机密钥（spec E6 + AC-02 系列）在 NIOSSH 层的可用性验证。
///
/// 这些用例直接打 PI-IOS 对 swift-nio-ssh 的 RSA 补丁（`Vendor/swift-nio-ssh`）：
/// 上游 0.15.1 既没有 RSA 私钥签名，也没有 rsa-sha2-* 主机密钥，所以必须有测试盯着。
final class RSAKeyTests: XCTestCase {
    func testRSASignaturesVerifyOnlyWithTheExpectedMessageAndAlgorithm() {
        let sha256Message = Data("pi-ios-userauth-payload".utf8)
        let sha512Message = Data("rsa-sha2-512".utf8)
        let cases: [(algorithm: NIOSSHRSASignatureAlgorithm, message: Data, mismatchedMessage: Data)] = [
            (.sha256, sha256Message, sha256Message + Data([0x00])),
            (.sha512, sha512Message, sha512Message),
        ]
        for (algorithm, message, mismatchedMessage) in cases {
            let label = String(describing: algorithm)
            do {
                let key = try makePrivateKey(fixture: "rsa2048_none", algorithm: algorithm)
                let signature = try key.signature(for: message)
                XCTAssertTrue(key.publicKey.isValidSignature(signature, forMessage: message, algorithm: algorithm), label)
                XCTAssertFalse(key.publicKey.isValidSignature(signature, forMessage: mismatchedMessage, algorithm: .sha256), label)
            } catch {
                XCTFail("\(label): \(error)")
            }
        }
    }

    func testRSAKeySizesAndOpenSSHPublicKeyRoundTrips() {
        for (fixture, bits) in [("rsa2048_none", 2048), ("rsa3072_none", 3072)] {
            do {
                let key = try makePrivateKey(fixture: fixture)
                let line = try SSHFixture.publicKeyLine(fixture)
                XCTAssertEqual(key.publicKey.keySize, bits, fixture)
                XCTAssertEqual(String(openSSHPublicKey: NIOSSHPrivateKey(rsaKey: key).publicKey), line, fixture)
                XCTAssertEqual(String(openSSHPublicKey: try NIOSSHPublicKey(openSSHPublicKey: line)), line, fixture)
            } catch {
                XCTFail("\(fixture): \(error)")
            }
        }
    }

    func testInvalidPrimeAndOversizedDERLengthAreRejected() throws {
        let fields = try RSAFields(openSSHPrivateKey: SSHFixture.text("rsa2048_none.key"))
        for invalid in [Data(), Data([0]), Data([1])] {
            XCTAssertThrowsError(try NIOSSHRSAPrivateKey(
                openSSHModulus: fields.modulus, publicExponent: fields.publicExponent,
                privateExponent: fields.privateExponent, coefficient: fields.coefficient,
                prime1: invalid, prime2: fields.prime2
            ))
            XCTAssertThrowsError(try NIOSSHRSAPrivateKey(
                openSSHModulus: fields.modulus, publicExponent: fields.publicExponent,
                privateExponent: fields.privateExponent, coefficient: fields.coefficient,
                prime1: fields.prime1, prime2: invalid
            ))
        }
        let badLength = Data([0x30, 0x01, 0x02, 0x88] + Array(repeating: 0xff, count: 8))
        XCTAssertThrowsError(try NIOSSHRSAPrivateKey(pkcs1DER: badLength))
    }

    // MARK: 辅助

    /// 用 fixture 的 RSA 字段构造 `NIOSSHRSAPrivateKey`（与生产解析器走同一个 init）。
    private func makePrivateKey(
        fixture: String,
        algorithm: NIOSSHRSASignatureAlgorithm = .sha256
    ) throws -> NIOSSHRSAPrivateKey {
        let fields = try RSAFields(openSSHPrivateKey: try SSHFixture.text("\(fixture).key"))
        return try NIOSSHRSAPrivateKey(
            openSSHModulus: fields.modulus,
            publicExponent: fields.publicExponent,
            privateExponent: fields.privateExponent,
            coefficient: fields.coefficient,
            prime1: fields.prime1,
            prime2: fields.prime2,
            signatureAlgorithm: algorithm
        )
    }
}

/// 从**未加密**的 `openssh-key-v1` 文本里取出 RSA 的 6 个整数字段。
/// 顺序按 OpenSSH 的 `ssh-rsa` 布局：n, e, d, iqmp, p, q。
struct RSAFields {
    var modulus: Data
    var publicExponent: Data
    var privateExponent: Data
    var coefficient: Data
    var prime1: Data
    var prime2: Data

    init(openSSHPrivateKey text: String) throws {
        let base64 = text
            .split(separator: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let data = Data(base64Encoded: base64) else { throw Failure.badFixture }
        var reader = SSHBinaryReaderForTests(data)
        guard reader.readBytes(15) == Data("openssh-key-v1\u{0}".utf8) else { throw Failure.badFixture }
        _ = reader.readString()  // cipher
        _ = reader.readString()  // kdf
        _ = reader.readString()  // kdf options
        guard reader.readUInt32() == 1 else { throw Failure.badFixture }
        _ = reader.readString()  // public key blob
        guard let privateSection = reader.readString() else { throw Failure.badFixture }

        var priv = SSHBinaryReaderForTests(privateSection)
        _ = priv.readUInt32()  // checkint 1
        _ = priv.readUInt32()  // checkint 2
        guard priv.readString() == Data("ssh-rsa".utf8) else { throw Failure.notRSA }
        guard let modulus = priv.readString(),
              let publicExponent = priv.readString(),
              let privateExponent = priv.readString(),
              let coefficient = priv.readString(),
              let prime1 = priv.readString(),
              let prime2 = priv.readString()
        else { throw Failure.badFixture }
        self.modulus = modulus
        self.publicExponent = publicExponent
        self.privateExponent = privateExponent
        self.coefficient = coefficient
        self.prime1 = prime1
        self.prime2 = prime2
    }

    enum Failure: Error { case badFixture, notRSA }
}

/// 与生产 `SSHBinaryReader` 独立的一份读取器（避免测试与实现同源导致断言失真）。
struct SSHBinaryReaderForTests {
    private let data: Data
    private var offset = 0

    init(_ data: Data) { self.data = data }

    mutating func readBytes(_ count: Int) -> Data? {
        guard offset + count <= data.count else { return nil }
        defer { offset += count }
        return Data(data[offset..<(offset + count)])
    }

    mutating func readUInt32() -> UInt32? {
        guard let bytes = readBytes(4) else { return nil }
        return bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    mutating func readString() -> Data? {
        guard let length = readUInt32() else { return nil }
        return readBytes(Int(length))
    }
}
