import XCTest

@testable import PIiOSCore

final class GitHubReleaseListTests: XCTestCase {
    private let exampleClientVersion = "3.0.0"
    // MARK: - 选中最新稳定发布

    func testSelectsHighestCompatibleStableReleaseWithCompleteTargetAssets() {
        XCTAssertNoThrow(try checkSelectsNewestStableReleaseForTargetArchitecture())
        checkChoosesHighestCompatibleVersionFromUnsortedReleases()
        checkSkipsDraftPrereleaseAndForeignTags()
        checkSkipsReleaseMissingTargetArtifactOrChecksum()
        XCTAssertNoThrow(try checkUsesOlderReleaseWhenNewestLacksTheArchitecture())
        checkSelectsOnlyReleasesCompatibleWithTheClient()
    }

    private func checkSelectsNewestStableReleaseForTargetArchitecture() throws {
        let candidate = try XCTUnwrap(
            AdaptorReleaseSelection.latest(from: Data(Self.json.utf8), target: .linuxArm64, clientVersion: exampleClientVersion)
        )
        XCTAssertEqual(candidate.version, "1.4.2")
        XCTAssertEqual(candidate.releaseTag, "pi-adaptor-v1.4.2")
        XCTAssertEqual(candidate.artifactName, "pi-adaptor-1.4.2-linux-arm64.tar.gz")
        XCTAssertEqual(
            candidate.baseURL,
            "https://github.com/RuidongWang/PI-adaptor/releases/download/pi-adaptor-v1.4.2"
        )
        XCTAssertEqual(
            candidate.checksumURL,
            "https://github.com/RuidongWang/PI-adaptor/releases/download/pi-adaptor-v1.4.2/pi-adaptor-1.4.2-linux-arm64.tar.gz.sha256"
        )

        let x64 = try XCTUnwrap(
            AdaptorReleaseSelection.latest(from: Data(Self.json.utf8), target: .linuxX64, clientVersion: exampleClientVersion)
        )
        XCTAssertEqual(x64.version, "1.4.2")
        XCTAssertEqual(x64.artifactName, "pi-adaptor-1.4.2-linux-x64.tar.gz")
        let customRepository = try XCTUnwrap(
            AdaptorReleaseSelection.latest(
                from: Data(Self.json.utf8),
                target: .linuxX64,
                repository: "Example/Other",
                clientVersion: exampleClientVersion
            )
        )
        XCTAssertEqual(
            customRepository.baseURL,
            "https://github.com/Example/Other/releases/download/pi-adaptor-v1.4.2"
        )
    }

    private func checkChoosesHighestCompatibleVersionFromUnsortedReleases() {
        // 排序只测未内置的发布；内置 Host 的最低 App 版本可以高于 Host 自身版本。
        let parts = PIAdaptorRelease.releaseVersion.split(separator: ".").compactMap { Int($0) }
        let major = parts.first ?? 0
        let minor = parts.count > 1 ? parts[1] : 0
        let patch = parts.count > 2 ? parts[2] : 0
        let base = "\(major).\(minor).\(patch + 1)"
        let middle = "\(major).\(minor).\(patch + 2)"
        let highest = "\(major).\(minor).\(patch + 3)"
        let entries = [base, highest, middle].map { version in
            let archive = "pi-adaptor-\(version)-linux-arm64.tar.gz"
            return Self.entry(tag: "pi-adaptor-v\(version)", assets: [archive, archive + ".sha256"])
        }
        XCTAssertEqual(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: base)?.version, base)
        XCTAssertEqual(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: middle)?.version, middle)
        XCTAssertEqual(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: highest)?.version, highest)
    }

    // MARK: - 跳过不稳定与非 PI-adaptor 发布

    private func checkSkipsDraftPrereleaseAndForeignTags() {
        let cases = [
            ("pi-adaptor-v9.9.9", "9.9.9", true, false),
            ("pi-adaptor-v8.8.8", "8.8.8", false, true),
            ("ios-v7.7.7", "7.7.7", false, false),
            ("pi-adaptor-v6.6.6-beta.1", "6.6.6-beta.1", false, false),
            ("pi-adaptor-v5.5.5+build", "5.5.5+build", false, false),
        ]
        var entries: [GitHubReleaseListEntry] = []
        for (tag, version, draft, prerelease) in cases {
            let archive = "pi-adaptor-\(version)-linux-arm64.tar.gz"
            let assets = [archive, archive + ".sha256"]
            let entry = Self.entry(tag: tag, assets: assets, draft: draft, prerelease: prerelease)
            XCTAssertNil(AdaptorReleaseSelection.latest(from: [entry], target: .linuxArm64, clientVersion: "10.0.0"), tag)
            if draft || prerelease {
                let published = Self.entry(tag: tag, assets: assets)
                XCTAssertEqual(AdaptorReleaseSelection.latest(from: [published], target: .linuxArm64,
                                                             clientVersion: "10.0.0")?.version, version, tag)
            }
            entries.append(entry)
        }
        XCTAssertNil(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: "10.0.0"))
    }

    private func checkSkipsReleaseMissingTargetArtifactOrChecksum() {
        let entries = [
            Self.entry(
                tag: "pi-adaptor-v3.0.0",
                assets: ["pi-adaptor-3.0.0-linux-arm64.tar.gz"] // 缺 .sha256
            ),
            Self.entry(
                tag: "pi-adaptor-v2.0.0",
                assets: ["pi-adaptor-2.0.0-linux-x64.tar.gz", "pi-adaptor-2.0.0-linux-x64.tar.gz.sha256"]
            ),
        ]
        XCTAssertNil(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: exampleClientVersion))
        XCTAssertEqual(
            AdaptorReleaseSelection.latest(from: entries, target: .linuxX64, clientVersion: exampleClientVersion)?.version,
            "2.0.0",
            "缺 .sha256 的发布要跳过，继续找可用的旧发布"
        )
    }

    private func checkUsesOlderReleaseWhenNewestLacksTheArchitecture() throws {
        let entries = [
            Self.entry(tag: "pi-adaptor-v2.0.0", assets: ["pi-adaptor-2.0.0-linux-x64.tar.gz", "pi-adaptor-2.0.0-linux-x64.tar.gz.sha256"]),
            Self.entry(
                tag: "pi-adaptor-v1.9.0",
                assets: [
                    "pi-adaptor-1.9.0-linux-arm64.tar.gz",
                    "pi-adaptor-1.9.0-linux-arm64.tar.gz.sha256",
                    "pi-adaptor-1.9.0-linux-x64.tar.gz",
                    "pi-adaptor-1.9.0-linux-x64.tar.gz.sha256",
                ]
            ),
        ]
        XCTAssertEqual(AdaptorReleaseSelection.latest(from: entries, target: .linuxArm64, clientVersion: exampleClientVersion)?.version, "1.9.0")
        XCTAssertEqual(AdaptorReleaseSelection.latest(from: entries, target: .linuxX64, clientVersion: exampleClientVersion)?.version, "2.0.0")
    }

    private func checkSelectsOnlyReleasesCompatibleWithTheClient() {
        func release(_ version: String, body: String? = nil) -> GitHubReleaseListEntry {
            let artifact = BootstrapPlatformProbe.artifactName(version: version, target: .linuxArm64)
            return GitHubReleaseListEntry(
                tagName: "pi-adaptor-v\(version)", draft: false, prerelease: false,
                assets: [.init(name: artifact), .init(name: artifact + ".sha256")], body: body
            )
        }
        let entries = [
            release("3.0.0", body: "<!-- pi-ios-min-version: invalid -->"),
            release("2.0.0", body: "说明\n<!-- pi-ios-min-version: 0.0.6 -->"),
            release(PIAdaptorRelease.releaseVersion, body: "<!-- pi-ios-min-version: 0.0.5 -->"),
            release("0.0.5"),
        ]
        XCTAssertEqual(AdaptorReleaseSelection.latest(
            from: entries, target: .linuxArm64, clientVersion: "0.0.5", minimumHostVersion: "0.0.5"
        )?.version, "0.0.5")
        XCTAssertEqual(AdaptorReleaseSelection.latest(
            from: entries, target: .linuxArm64, clientVersion: "0.0.6"
        )?.version, "2.0.0")
        XCTAssertNil(AdaptorReleaseSelection.latest(from: [release("0.0.5")], target: .linuxArm64))

        // A permissive release note cannot lower the bundled client minimum.
        let version = PIAdaptorRelease.releaseVersion
        let entry = release(version, body: "<!-- pi-ios-min-version: 0.0.0 -->")
        XCTAssertEqual(entry.tagName, PIAdaptorRelease.releaseTag)
        func selected(_ client: String) -> String? {
            AdaptorReleaseSelection.latest(from: [entry], target: .linuxArm64, clientVersion: client)?.version
        }
        XCTAssertNil(selected("0.0.0"))
        XCTAssertEqual(selected(PIAdaptorRelease.minimumBundledClientVersion), version)
        XCTAssertEqual(selected(PIAdaptorRelease.clientReleaseVersion), version)
        if !AdaptorReleaseSelection.meetsMinimum(version: version, minimum: PIAdaptorRelease.minimumBundledClientVersion) {
            XCTAssertNil(selected(version))
        }
    }

    // MARK: - 解析容错

    func testReleaseMetadataControlsBundleWarningsAndRuntimeCompatibility() {
        checkReleaseDecodingHandlesMalformedPayloadExtraFieldsAndAssetDigests()
        checkStableVersionRequiresNumericDotComponents()
        checkNumericallyEqualVersionsSelectTheSameReleaseInEitherOrder()
        checkStableNumericComponentsComparePastMachineIntegerLimits()
        AdaptorRuntimeVersionPolicyChecks().checkOnlyMatchingRuntimesAtOrAboveTheNumericMinimumAreCompatible()
        checkWarnsOnlyForAnOlderParseableBundledRelease()
    }

    private func checkReleaseDecodingHandlesMalformedPayloadExtraFieldsAndAssetDigests() {
        XCTAssertNil(AdaptorReleaseSelection.latest(from: Data("not json".utf8), target: .linuxArm64))
        XCTAssertNil(AdaptorReleaseSelection.latest(from: Data("{}".utf8), target: .linuxArm64))
        XCTAssertNil(AdaptorReleaseSelection.latest(from: Data("[]".utf8), target: .linuxArm64))

        do {
            let json = """
            [{
              "id": 49,
              "tag_name": "pi-adaptor-v1.0.0",
              "name": "PI-adaptor 1.0.0",
              "draft": false,
              "prerelease": false,
              "assets": [
                {"id": 1, "name": "pi-adaptor-1.0.0-linux-arm64.tar.gz", "size": 1024},
                {"id": 2, "name": "pi-adaptor-1.0.0-linux-arm64.tar.gz.sha256", "size": 64}
              ]
            }]
            """
            let candidate = try XCTUnwrap(
                AdaptorReleaseSelection.latest(from: Data(json.utf8), target: .linuxArm64, clientVersion: exampleClientVersion)
            )
            XCTAssertEqual(candidate.version, "1.0.0")
        } catch {
            XCTFail("UnknownFieldsAreIgnored: \(error)")
        }

        let digest = String(repeating: "ab", count: 32)
        let cases: [(header: String, expected: String?, checksumField: String)] = [
            ("sha256:\(digest.uppercased())", digest, #", "digest": null"#),
            ("md5:abcd", nil, ""),
            ("sha256:not-hex", nil, ""),
            ("sha256:", nil, ""),
            ("sha256:\(String(repeating: "a", count: 63))", nil, ""),
        ]
        for entry in cases {
            let json = """
            [{
              "tag_name": "pi-adaptor-v1.0.0",
              "draft": false,
              "prerelease": false,
              "assets": [
                {"name": "pi-adaptor-1.0.0-linux-arm64.tar.gz", "digest": "\(entry.header)"},
                {"name": "pi-adaptor-1.0.0-linux-arm64.tar.gz.sha256"\(entry.checksumField)}
              ]
            }]
            """
            let candidate = AdaptorReleaseSelection.latest(from: Data(json.utf8), target: .linuxArm64, clientVersion: exampleClientVersion)
            XCTAssertNotNil(candidate, entry.header)
            XCTAssertEqual(candidate?.pinnedChecksum, entry.expected, entry.header)
        }
    }

    // MARK: - 稳定版本形态

    private func checkStableVersionRequiresNumericDotComponents() {
        for value in ["1", "1.2", "1.2.3", "10.20.30"] {
            XCTAssertTrue(AdaptorReleaseSelection.isStableVersion(value), value)
        }
        for value in ["", ".", ".1", "1.", "1..2", "1.2.3-beta.1", "1.2.3+build", "v1.2.3", "1.2.3/evil", "１.２"] {
            XCTAssertFalse(AdaptorReleaseSelection.isStableVersion(value), value)
        }
    }

    private func checkNumericallyEqualVersionsSelectTheSameReleaseInEitherOrder() {
        let entries = ["1.0.0", "1", "1.0"].map { version in
            let archive = "pi-adaptor-\(version)-linux-arm64.tar.gz"
            return Self.entry(tag: "pi-adaptor-v\(version)", assets: [archive, archive + ".sha256"])
        }
        for candidates in [entries, Array(entries.reversed())] {
            let selection = AdaptorReleaseSelection.latest(from: candidates, target: .linuxArm64, clientVersion: "1")
            XCTAssertEqual(selection?.releaseTag, "pi-adaptor-v1")
            XCTAssertEqual(selection?.artifactName, "pi-adaptor-1-linux-arm64.tar.gz")
        }
    }

    private func checkStableNumericComponentsComparePastMachineIntegerLimits() {
        let wide = "9223372036854775808.1"
        XCTAssertTrue(AdaptorReleaseSelection.isStableVersion(wide))
        XCTAssertTrue(AdaptorReleaseSelection.meetsMinimum(version: wide, minimum: "9223372036854775807.999"))
        XCTAssertTrue(AdaptorReleaseSelection.meetsMinimum(version: wide, minimum: "0009223372036854775808.01.00"))
        XCTAssertFalse(AdaptorReleaseSelection.meetsMinimum(version: wide, minimum: "9223372036854775808.2"))
    }

    // MARK: - 工具

    private static func entry(
        tag: String,
        assets: [String],
        draft: Bool = false,
        prerelease: Bool = false
    ) -> GitHubReleaseListEntry {
        GitHubReleaseListEntry(
            tagName: tag,
            draft: draft,
            prerelease: prerelease,
            assets: assets.map { GitHubReleaseListEntry.Asset(name: $0) }
        )
    }

    private static let json = """
    [
      {
        "tag_name": "ios-v9.9.9",
        "draft": false,
        "prerelease": false,
        "assets": [{"name": "PI-IOS-9.9.9.zip"}]
      },
      {
        "tag_name": "pi-adaptor-v1.5.0-rc.1",
        "draft": false,
        "prerelease": true,
        "assets": [
          {"name": "pi-adaptor-1.5.0-rc.1-linux-arm64.tar.gz"},
          {"name": "pi-adaptor-1.5.0-rc.1-linux-arm64.tar.gz.sha256"}
        ]
      },
      {
        "tag_name": "pi-adaptor-v1.4.2",
        "draft": false,
        "prerelease": false,
        "assets": [
          {"name": "pi-adaptor-1.4.2-linux-arm64.tar.gz"},
          {"name": "pi-adaptor-1.4.2-linux-arm64.tar.gz.sha256"},
          {"name": "pi-adaptor-1.4.2-linux-x64.tar.gz"},
          {"name": "pi-adaptor-1.4.2-linux-x64.tar.gz.sha256"}
        ]
      },
      {
        "tag_name": "pi-adaptor-v1.3.0",
        "draft": false,
        "prerelease": false,
        "assets": [
          {"name": "pi-adaptor-1.3.0-linux-arm64.tar.gz"},
          {"name": "pi-adaptor-1.3.0-linux-arm64.tar.gz.sha256"}
        ]
      }
    ]
    """
}
