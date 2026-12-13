import XCTest

@testable import PIiOSNet

final class HostKeyTrustTests: XCTestCase {
    /// 用 `ssh-keygen` 生成的真实 ed25519 公钥作 fixture（只有公钥，无任何凭证风险）。
    private let ed25519PublicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILB11ifY0Z88i5R3qXuNU0/FIcXSAky9lgfG3dgHs7+a pi-ios-test"

    func testFingerprintMatchesOpenSSHKeyBytesAndRejectsMalformedKeys() throws {
        do {
            // SHA-256 known answers from `ssh-keygen -lf`, including the unpadded base64 format.
            let cases: [(line: String, algorithm: String, fingerprint: String)] = [
                (ed25519PublicKey, "ssh-ed25519", "SHA256:2Jsa2T7Nsgl4KWoF566A7+ud7585/d76u9LSydV0MBs"),
                (try SSHFixture.publicKeyLine("rsa2048_none"), "ssh-rsa", "SHA256:0ZmiwQo4Yhj6eq1DD4D0HWcrzYl1usSZ4Q4l6hVqOhc"),
                (try SSHFixture.publicKeyLine("rsa3072_none"), "ssh-rsa", "SHA256:L8Jmj8AM+B3joJmdr08Rg4XZ52dONQy4aFzLu6MB3d4"),
            ]
            for (line, algorithm, fingerprint) in cases {
                do {
                    let key = try SSHHostKey(openSSHPublicKey: line)
                    XCTAssertEqual(key.algorithm, algorithm, fingerprint)
                    XCTAssertEqual(key.fingerprint, fingerprint)
                } catch {
                    XCTFail("\(fingerprint): \(error)")
                }
            }
        } catch {
            XCTFail("HostKeyFingerprintsMatchOpenSSH: \(error)")
        }

        XCTAssertThrowsError(try SSHHostKey(openSSHPublicKey: "onlyonefield"))
        XCTAssertThrowsError(try SSHHostKey(openSSHPublicKey: "ssh-ed25519 not-base64!!"))

        let blob = Data([0x00, 0x01, 0x02, 0xFF])
        let fingerprint = SSHHostKey.fingerprint(ofBlob: blob)
        XCTAssertEqual(fingerprint, SSHHostKey.fingerprint(ofBlob: blob))
        XCTAssertNotEqual(fingerprint, SSHHostKey.fingerprint(ofBlob: Data([0x00, 0x01, 0x02])))

        // 协商算法名（rsa-sha2-256 / rsa-sha2-512 / ssh-rsa）不参与指纹计算：
        // 同一份 blob 无论用哪个算法名协商，用户看到的指纹都必须一样。
        do {
            let line = try SSHFixture.publicKeyLine("rsa2048_none")
            let blob = String(line.split(separator: " ")[1])
            let byBlob = SSHHostKey(algorithm: "ssh-rsa", blobBase64: blob)
            for algorithm in ["rsa-sha2-256", "rsa-sha2-512"] {
                XCTAssertEqual(SSHHostKey(algorithm: algorithm, blobBase64: blob).fingerprint, byBlob.fingerprint, algorithm)
            }
        }
    }

    func testHostKeyTrustForFirstUseMatchingAndChangedKeys() throws {
        let ecdsa = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBKxagoNscXik"
            + "Y72al4HslKW+E6pWiESLzuvoAJ0Hyhowk60fE7x5QK9BLtVBq408ou/ENzqYKS/YmMaXOepcG8A= pi-ios-test-ec"
        let rsa = try SSHFixture.publicKeyLine("rsa2048_none")
        let cases = [(ed25519PublicKey, ecdsa), (rsa, try SSHFixture.publicKeyLine("rsa3072_none"))]
        for (original, replacement) in cases {
            do {
                let pinned = try SSHHostKey(openSSHPublicKey: original)
                let same = try SSHHostKey(openSSHPublicKey: original)
                let different = try SSHHostKey(openSSHPublicKey: replacement)
                XCTAssertEqual(HostKeyTrust.evaluate(presented: pinned, pinned: nil), .firstUse, pinned.algorithm)
                XCTAssertEqual(HostKeyTrust.evaluate(presented: same, pinned: pinned), .matches, pinned.algorithm)
                XCTAssertEqual(HostKeyTrust.evaluate(presented: different, pinned: pinned), .changed(pinned: pinned), pinned.algorithm)
            } catch {
                XCTFail("host key \(original.prefix(24)): \(error)")
            }
        }
    }
}
