import XCTest

@testable import PIiOSCore

final class BootstrapReleaseTests: XCTestCase {
    private let digest = String(repeating: "0123456789abcdef", count: 4)
    private let artifactName = "pi-adaptor-2.0.1-linux-x64.tar.gz"

    func testReleaseCoordinatesAndChecksumsPinTheExactPublishedArtifact() {
        XCTAssertNoThrow(try checkPublishedAndPatchedTargetsRequireSafePinnedCoordinates())
        checkChecksumMustBeCompleteAndMatchTheArtifactAndRelease()
    }

    private func checkPublishedAndPatchedTargetsRequireSafePinnedCoordinates() throws {
        do {
            let x64 = try XCTUnwrap(
                PIAdaptorRelease(version: "2.0.1", target: .linuxX64)
            )
            XCTAssertEqual(x64.repository, "RuidongWang/PI-adaptor")
            XCTAssertEqual(x64.version, "2.0.1")
            XCTAssertEqual(x64.releaseTag, "pi-adaptor-v2.0.1")
            XCTAssertEqual(x64.bundleDirectoryName, "pi-adaptor-2.0.1-linux-x64")
            XCTAssertEqual(x64.artifactName, artifactName)
            XCTAssertEqual(x64.serverName, "pi-adaptor")
            XCTAssertEqual(x64.unitName, "pi-adaptor.service")
            XCTAssertEqual(x64.minimumNodeVersion, "22.19.0")
            XCTAssertEqual(
                x64.artifactURL,
                "https://github.com/RuidongWang/PI-adaptor/releases/download/pi-adaptor-v2.0.1/\(artifactName)"
            )
            XCTAssertEqual(
                x64.checksumURL,
                "https://github.com/RuidongWang/PI-adaptor/releases/download/pi-adaptor-v2.0.1/\(artifactName).sha256"
            )

            let arm64 = try XCTUnwrap(
                PIAdaptorRelease(version: "v2.0.1", target: .linuxArm64)
            )
            XCTAssertEqual(arm64.version, "2.0.1")
            XCTAssertEqual(arm64.bundleDirectoryName, "pi-adaptor-2.0.1-linux-arm64")
            XCTAssertEqual(arm64.artifactName, "pi-adaptor-2.0.1-linux-arm64.tar.gz")
        } catch {
            XCTFail("ReleaseCoordinatesForBothPublishedLinuxTargets: \(error)")
        }

        XCTAssertNil(PIAdaptorRelease(version: "", target: .linuxX64))
        XCTAssertNil(PIAdaptorRelease(version: "v", target: .linuxX64))
        XCTAssertNil(PIAdaptorRelease(version: "2.0.1/other", target: .linuxX64))
        XCTAssertNil(PIAdaptorRelease(version: "2.0.1 beta", target: .linuxX64))
        XCTAssertNil(PIAdaptorRelease(version: "2.0.1", target: .linuxX64, repository: "vastsa"))
        XCTAssertNil(PIAdaptorRelease(version: "2.0.1", target: .linuxX64, repository: "a/b/c"))
        XCTAssertNil(PIAdaptorRelease(version: "2.0.1", target: .linuxX64, repository: "owner/repo?x=1"))
        XCTAssertNil(
            PIAdaptorRelease(
                version: PIAdaptorRelease.patchedReleaseVersion,
                target: .linuxArm64,
                baseURL: "http://user@example.test/releases",
                pinnedChecksum: digest
            )
        )
        XCTAssertNil(
            PIAdaptorRelease(
                version: PIAdaptorRelease.patchedReleaseVersion,
                target: .linuxArm64,
                baseURL: "file:///tmp/releases",
                pinnedChecksum: digest
            )
        )
        XCTAssertNil(
            PIAdaptorRelease(
                version: PIAdaptorRelease.patchedReleaseVersion,
                target: .linuxArm64,
                baseURL: "http://example.test/releases",
                pinnedChecksum: "not-a-digest"
            )
        )

        XCTAssertEqual(
            PIAdaptorRelease.defaultPatchedBaseURL,
            "https://github.com/RuidongWang/PI-adaptor/releases/download/\(PIAdaptorRelease.patchedReleaseTag)"
        )
        let arm64 = try XCTUnwrap(PIAdaptorRelease.patched(target: .linuxArm64))
        XCTAssertEqual(arm64.version, PIAdaptorRelease.patchedReleaseVersion)
        XCTAssertEqual(arm64.pinnedChecksum, PIAdaptorRelease.patchedChecksums[.linuxArm64])
        XCTAssertEqual(
            arm64.artifactURL,
            "\(PIAdaptorRelease.defaultPatchedBaseURL)/pi-adaptor-\(PIAdaptorRelease.patchedReleaseVersion)-linux-arm64.tar.gz"
        )
        XCTAssertEqual(arm64.checksumURL, arm64.artifactURL + ".sha256")
        let x64 = try XCTUnwrap(PIAdaptorRelease.patched(target: .linuxX64))
        XCTAssertEqual(x64.pinnedChecksum, PIAdaptorRelease.patchedChecksums[.linuxX64])
        XCTAssertEqual(x64.target, .linuxX64)
    }

    private func checkChecksumMustBeCompleteAndMatchTheArtifactAndRelease() {
        XCTAssertEqual(PIAdaptorRelease.normalizeChecksum(" \(digest.uppercased())\n"), digest)
        XCTAssertNil(PIAdaptorRelease.normalizeChecksum(String(digest.dropLast())))
        XCTAssertNil(PIAdaptorRelease.normalizeChecksum(digest + "0"))
        XCTAssertNil(PIAdaptorRelease.normalizeChecksum(String(digest.dropLast()) + "g"))
        XCTAssertNil(PIAdaptorRelease.normalizeChecksum(""))

        XCTAssertEqual(
            PIAdaptorRelease.parseChecksumFile("\(digest.uppercased())  \(artifactName)\n", artifactName: artifactName),
            digest
        )
        XCTAssertEqual(
            PIAdaptorRelease.parseChecksumFile("\(digest) *\(artifactName)\n", artifactName: artifactName),
            digest
        )
        XCTAssertEqual(
            PIAdaptorRelease.parseChecksumFile("\(digest)  /tmp/build/\(artifactName)\n", artifactName: artifactName),
            digest
        )
        XCTAssertEqual(
            PIAdaptorRelease.parseChecksumFile("# generated by release.sh\n\n\(digest)  \(artifactName)\n", artifactName: artifactName),
            digest
        )
        XCTAssertNil(
            PIAdaptorRelease.parseChecksumFile(
                "\(digest)  pi-host-0.21.0-linux-x64.tar.gz\n",
                artifactName: artifactName
            )
        )

        let tampered = String(digest.dropLast()) + "e"
        XCTAssertTrue(PIAdaptorRelease.checksumMatches(digest.uppercased(), digest))
        XCTAssertFalse(PIAdaptorRelease.checksumMatches(tampered, digest))
        XCTAssertFalse(PIAdaptorRelease.checksumMatches("", ""))

        XCTAssertTrue(PIAdaptorRelease.versionsMatch("v2.0.1", "2.0.1"))
        XCTAssertTrue(PIAdaptorRelease.versionsMatch(" 2.0.1 ", "v2.0.1"))
        XCTAssertFalse(PIAdaptorRelease.versionsMatch("2.0.0", "2.0.1"))
        XCTAssertFalse(PIAdaptorRelease.versionsMatch("", ""))
        XCTAssertFalse(PIAdaptorRelease.versionsMatch("v", ""))
    }
}
