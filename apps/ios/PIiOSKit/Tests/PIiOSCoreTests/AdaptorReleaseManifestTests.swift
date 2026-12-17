import XCTest

@testable import PIiOSCore

/// 发布坐标漂移守卫：仓库根的 `host-release.json` 是唯一权威源，
/// 这里的常量必须与它逐项一致——不一致就让测试失败，而不是静默装回旧包。
///
/// 典型事故：只改了 `patchedReleaseVersion` 没重发资产，或重发了同版本号的资产却没改
/// `patchedChecksums`，结果「重新安装」永远装回旧字节。
final class AdaptorReleaseManifestTests: XCTestCase {
    private static func manifest() throws -> [String: Any] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        url.appendPathComponent("apps/pi-adaptor/host-release.json")
        let data = try Data(contentsOf: url)
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any], "host-release.json 顶层必须是对象")
    }

    func testBundledReleaseMatchesManifestAndPinnedArtifacts() throws {
        let manifest = try Self.manifest()
        do {
            let version = try XCTUnwrap(manifest["version"] as? String)
            let tag = try XCTUnwrap(manifest["releaseTag"] as? String)
            let repository = try XCTUnwrap(manifest["repository"] as? String)

            XCTAssertEqual(version, PIAdaptorRelease.patchedReleaseVersion, "版本号必须在 host-release.json 与 PIAdaptorRelease 之间一致")
            XCTAssertEqual(tag, PIAdaptorRelease.patchedReleaseTag, "发布标签必须由版本派生，且与 manifest 一致")
            XCTAssertEqual(repository, PIAdaptorRelease.patchedRepository, "发布仓库必须一致")
            XCTAssertEqual(manifest["schemaVersion"] as? Int, 2)
            XCTAssertEqual(manifest["protocolVersion"] as? String, "2.0.0")
            XCTAssertEqual(
                PIAdaptorRelease.defaultPatchedBaseURL,
                "https://github.com/\(repository)/releases/download/\(tag)",
                "下载地址必须由仓库 + 标签派生"
            )

            let install = try XCTUnwrap(manifest["install"] as? [String: Any])
            XCTAssertEqual(install["unitName"] as? String, PIAdaptorRelease.unitName)
            XCTAssertEqual(install["entrypoint"] as? String, PIAdaptorRelease.entrypoint)
            XCTAssertEqual(install["minimumNodeVersion"] as? String, PIAdaptorRelease.minimumNodeVersion)
            let runtime = try XCTUnwrap(manifest["runtime"] as? [String: Any])
            XCTAssertEqual(runtime["serverName"] as? String, PIAdaptorRelease.runtimeServerName)

            XCTAssertEqual(version, version.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertNotNil(PIAdaptorRelease.canonicalVersion(version), "版本必须能安全出现在资产名与 URL 里")

            var url = URL(fileURLWithPath: #filePath)
            for _ in 0..<6 { url.deleteLastPathComponent() }
            url.appendPathComponent("apps/pi-adaptor/package.json")
            let package = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            )
            XCTAssertEqual(version, package["version"] as? String)
            XCTAssertEqual(package["name"] as? String, "@pi-ios/pi-adaptor")
        } catch {
            XCTFail("ManifestVersionAndTagMatchAppAndPackageConstants: \(error)")
        }

        do {
            let artifacts = try XCTUnwrap(manifest["artifacts"] as? [String: [String: Any]])
            let expectedKeys = ["linux-x64", "linux-arm64"]
            XCTAssertEqual(Set(artifacts.keys), Set(expectedKeys), "只允许两个已发布的 Linux 目标")

            let mapping: [String: BootstrapArtifactTarget] = ["linux-x64": .linuxX64, "linux-arm64": .linuxArm64]
            for (key, target) in mapping {
                let entry = try XCTUnwrap(artifacts[key])
                let sha = try XCTUnwrap(entry["sha256"] as? String)
                let file = try XCTUnwrap(entry["file"] as? String)
                let bundle = try XCTUnwrap(entry["bundleDirectory"] as? String)
                XCTAssertEqual(sha, PIAdaptorRelease.patchedChecksums[target], "\(key) 的 pinned sha256 必须与 manifest 一致")
                XCTAssertEqual(file, "\(bundle).tar.gz", "\(key) 的资产名必须是 <bundleDirectory>.tar.gz")

                let release = try XCTUnwrap(PIAdaptorRelease.patched(target: target))
                XCTAssertEqual(release.artifactName, file)
                XCTAssertEqual(release.bundleDirectoryName, bundle)
                XCTAssertEqual(release.pinnedChecksum, sha)
                XCTAssertEqual(release.artifactURL, "\(PIAdaptorRelease.defaultPatchedBaseURL)/\(file)")
            }
        } catch {
            XCTFail("ManifestArtifactsMatchPinnedChecksumsAndNames: \(error)")
        }

        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        url.appendPathComponent("apps/ios/PI-IOS.xcodeproj/project.pbxproj")
        let pbxproj = try String(contentsOf: url, encoding: .utf8)

        let marketing = Self.pbxprojValues("MARKETING_VERSION", in: pbxproj)
        XCTAssertFalse(marketing.isEmpty, "project.pbxproj 必须声明 MARKETING_VERSION")
        XCTAssertEqual(marketing, [PIAdaptorRelease.clientReleaseVersion])
        XCTAssertTrue(AdaptorReleaseSelection.meetsMinimum(
            version: PIAdaptorRelease.clientReleaseVersion, minimum: PIAdaptorRelease.minimumBundledClientVersion
        ))
        XCTAssertNil(BootstrapBundleVersionPolicy.fallbackWarning(
            appVersion: PIAdaptorRelease.clientReleaseVersion, bundledReleaseVersion: PIAdaptorRelease.releaseVersion
        ))

        let buildNumbers = Self.pbxprojValues("CURRENT_PROJECT_VERSION", in: pbxproj)
        XCTAssertFalse(buildNumbers.isEmpty, "project.pbxproj 必须声明 CURRENT_PROJECT_VERSION")
        for value in buildNumbers {
            let number = Int(value)
            XCTAssertNotNil(number, "CURRENT_PROJECT_VERSION 必须是整数，实际：\(value)")
            XCTAssertGreaterThan(number ?? 0, 0)
        }
    }

    private static func pbxprojValues(_ key: String, in source: String) -> Set<String> {
        let pattern = "(?m)^\\s*" + key + " = ([^;]+);"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        let values = regex.matches(in: source, range: range).compactMap { match -> String? in
            guard let capture = Range(match.range(at: 1), in: source) else { return nil }
            return source[capture].trimmingCharacters(in: CharacterSet(charactersIn: " \"")).description
        }
        return Set(values)
    }
}
