import Foundation

/// Generates the only script executed on the remote host.
///
/// Pairing-token stdout is consumed through an owner-only FIFO. It is never
/// redirected into a persistent log. The script pauses at `pair` and
/// `verify-device`; the runner performs those client-side callbacks and writes
/// a non-secret result marker so the script can advance.
public enum BootstrapScriptBuilder {
    private static let assignmentsPlaceholder = "# __PI_IOS_BOOTSTRAP_CONFIG_ASSIGNMENTS__"

    private static let scriptTemplate: String = {
        guard let url = Bundle.module.url(forResource: "bootstrap-adaptor", withExtension: "sh") else {
            preconditionFailure("Missing bundled resource bootstrap-adaptor.sh in PIiOSCore")
        }
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("Failed to read bundled resource bootstrap-adaptor.sh")
        }
        let template = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
        precondition(
            template.contains(assignmentsPlaceholder),
            "bootstrap-adaptor.sh is missing placeholder \(assignmentsPlaceholder)"
        )
        return template
    }()

    public static func build(_ configuration: BootstrapScriptConfiguration) -> String {
        let release = configuration.release
        let assignments = [
            shellQuote(release.version),
            shellQuote(release.artifactURL),
            shellQuote(release.checksumURL),
            shellQuote(release.pinnedChecksum ?? ""),
            shellQuote(release.artifactName),
            shellQuote(release.bundleDirectoryName),
            shellQuote(release.target.rawValue),
            shellQuote(release.serverName),
            shellQuote(release.unitName),
            shellQuote(release.minimumNodeVersion),
            String(configuration.port),
            String(configuration.pairingLifetimeMilliseconds),
            String(configuration.readyTimeoutSeconds),
            String(configuration.pairTimeoutSeconds),
            String(configuration.stopTimeoutSeconds),
            String(configuration.verifyTimeoutSeconds),
            shellQuote(configuration.attemptId),
            shellQuote(configuration.hostPlatform),
            shellQuote(configuration.hostArchitecture),
            configuration.force ? "1" : "0",
            configuration.direct == nil ? "0" : "1",
            shellQuote(configuration.direct?.directName ?? ""),
            String(configuration.direct?.directPort ?? 0),
            shellQuote(configuration.direct?.sanExpression ?? ""),
        ]
        let variableNames = [
            "VERSION",
            "ARTIFACT_URL",
            "CHECKSUM_URL",
            "PINNED_SHA256",
            "ARTIFACT_NAME",
            "BUNDLE_DIR",
            "TARGET",
            "SERVER_NAME",
            "UNIT_NAME",
            "MIN_NODE_VERSION",
            "PORT",
            "PAIRING_LIFETIME_MS",
            "READY_TIMEOUT_SEC",
            "PAIR_TIMEOUT_SEC",
            "STOP_TIMEOUT_SEC",
            "VERIFY_TIMEOUT_SEC",
            "ATTEMPT_ID",
            "HOST_PLATFORM",
            "HOST_ARCH",
            "FORCE_INSTALL",
            "DIRECT_REQUESTED",
            "DIRECT_NAME",
            "DIRECT_PORT",
            "DIRECT_SAN",
        ]
        let assignmentBlock = zip(variableNames, assignments)
            .map { "\($0)=\($1)" }
            .joined(separator: "\n")

        guard let range = scriptTemplate.range(of: assignmentsPlaceholder) else {
            preconditionFailure("bootstrap-adaptor.sh is missing placeholder \(assignmentsPlaceholder)")
        }
        return scriptTemplate.replacingCharacters(in: range, with: assignmentBlock)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
