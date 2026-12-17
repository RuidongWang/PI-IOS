import Foundation

public enum BootstrapBundleVersionPolicy {
    public static func fallbackWarning(
        appVersion: String?,
        bundledReleaseVersion: String
    ) -> String? {
        guard let rawAppVersion = appVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawAppVersion.isEmpty,
              let appVersion = PIAdaptorRelease.canonicalVersion(rawAppVersion) else {
            return nil
        }
        guard appVersion != bundledReleaseVersion else { return nil }
        if appVersion == PIAdaptorRelease.clientReleaseVersion,
           bundledReleaseVersion == PIAdaptorRelease.releaseVersion,
           AdaptorReleaseSelection.meetsMinimum(version: appVersion, minimum: PIAdaptorRelease.minimumBundledClientVersion) {
            return nil
        }
        return "App \(appVersion) · 内置 \(bundledReleaseVersion)。"
            + "解析不到最新发布时会安装内置版本；请换配套构建。"
    }
}
