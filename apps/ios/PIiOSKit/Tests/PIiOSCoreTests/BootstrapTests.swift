import XCTest

@testable import PIiOSCore

/// 契约 §5.1 / §5.2 / §5.3；spec AC-01.1 / AC-01.2 / AC-01.3 / AC-01.5 / AC-01.6 / AC-01.9。
final class BootstrapTests: XCTestCase {
    // MARK: - 步骤严格顺序（AC-01.1）

    func testInstallProgressFollowsStepsBytesAndSupportedTargetsThroughFailure() {
        XCTAssertNoThrow(try checkAC01_1_stepOrderProgressionAndStateDecoding())
        XCTAssertNoThrow(try checkFailedStatePreservesKnownAndUnrecognizedCodes())
        XCTAssertNoThrow(try checkFailureDetailsExposeLegacyUnitsAndRecoveryState())
        XCTAssertNoThrow(try checkFailureDetailsExposeRollbackStepAndServerDiagnostics())
        checkAC01_9_clientSideFailureCodesAreDistinctFromUpstream()
        checkAC01_5_onlySupportedLinuxTargetsSelectArtifacts()
        checkAC01_1_stallThresholdIsFiveMinutes()
        checkAC01_1_stallResetsWhenProgressResumes()
        checkAC01_1_progressSampleUsesStepAndDownloadedBytesOnly()
    }

    private func checkAC01_1_stepOrderProgressionAndStateDecoding() throws {
        XCTAssertEqual(
            BootstrapStep.ordered.map(\.rawValue),
            [
                "probe", "resolve", "download", "verify", "extract", "activate", "write-unit",
                "start-pair", "pair", "stop-manual", "start-unit", "verify-device", "done",
            ]
        )
        for (index, step) in BootstrapStep.ordered.enumerated() {
            XCTAssertEqual(step.order, index)
            XCTAssertTrue(step.isKnown)
        }

        let previous = state(step: .activate, attemptId: "boot_1")
        let regressed = state(step: .download, attemptId: "boot_1")
        let issues = BootstrapStateValidator.issues(previous: previous, current: regressed)
        XCTAssertTrue(issues.contains(.stepRegression(from: .activate, to: .download)))
        XCTAssertTrue(issues.contains(.attemptIdUnchanged("boot_1")), "重新安装必须换 attemptId（§5.2）")

        let newAttempt = state(step: .download, attemptId: "boot_2")
        let forwardOnly = BootstrapStateValidator.issues(previous: previous, current: newAttempt)
        XCTAssertTrue(
            forwardOnly.contains(.stepRegression(from: .activate, to: .download)),
            "步骤倒退本身仍要报告"
        )
        XCTAssertFalse(forwardOnly.contains(.attemptIdUnchanged("boot_2")))
        let shortCircuit = BootstrapStateValidator.issues(
            previous: state(step: .resolve, attemptId: "boot_1"),
            current: state(step: .activate, attemptId: "boot_1")
        )
        XCTAssertTrue(shortCircuit.isEmpty, "已安装同版本可跳过 download/verify/extract：\(shortCircuit)")
        XCTAssertEqual(BootstrapStep.shortCircuitableSteps, [.download, .verify, .extract])

        do {
            let issues = BootstrapStateValidator.issues(previous: nil, current: state(step: .unknown("frobnicate"), attemptId: "boot_1"))
            XCTAssertTrue(issues.contains(.unknownStep("frobnicate")))
            XCTAssertEqual(BootstrapStep(raw: "frobnicate"), .unknown("frobnicate"))
            XCTAssertNil(BootstrapStep(raw: "frobnicate").order)
        }

        let json = """
        {
          "version": 1,
          "attemptId": "boot_20260101T101500Z_a1b2",
          "step": "probe",
          "status": "running",
          "host": { "platform": "linux", "arch": "arm64" },
          "artifact": {
            "name": "pi-host-0.21.0-linux-arm64.tar.gz",
            "sha256": "abc",
            "bytes": 72584207,
            "downloadedBytes": 0
          },
          "service": { "unitPath": "/etc/systemd/system/pi-host.service", "state": "absent" },
          "error": null,
          "updatedAt": "2026-01-01T10:15:00Z"
        }
        """
        let file = try JSONDecoder().decode(BootstrapStateFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.attemptId, "boot_20260101T101500Z_a1b2")
        XCTAssertEqual(file.step, .probe)
        XCTAssertEqual(file.status, .running)
        XCTAssertEqual(file.host, BootstrapHostInfo(platform: "linux", arch: "arm64"))
        XCTAssertEqual(file.artifact?.name, "pi-host-0.21.0-linux-arm64.tar.gz")
        XCTAssertEqual(file.artifact?.bytes, 72_584_207)
        XCTAssertEqual(file.artifact?.downloadedBytes, 0)
        XCTAssertEqual(file.service?.unitPath, "/etc/systemd/system/pi-host.service")
        XCTAssertEqual(file.service?.state, "absent")
        XCTAssertEqual(file.updatedAt, "2026-01-01T10:15:00Z")
        XCTAssertEqual(file.outcome, .running)
        XCTAssertNil(file.failureCode)
    }

    // MARK: - 状态文件（AC-01.1）

    private func checkFailedStatePreservesKnownAndUnrecognizedCodes() throws {
        let cases: [(step: String, code: String, expected: BootstrapFailureCode)] = [
            ("verify", "checksum-mismatch", .checksumMismatch),
            ("extract", "brand-new-die", .unknown("brand-new-die")),
        ]
        for entry in cases {
            let file = try decode(step: entry.step, status: "failed", error: #"{"code":"\#(entry.code)"}"#)
            XCTAssertEqual(file.outcome, .failed(entry.expected), entry.code)
            XCTAssertTrue(file.outcome.isFailed, entry.code)
            XCTAssertEqual(file.failureCode, entry.expected, entry.code)
            XCTAssertEqual(file.failureCode?.rawValue, entry.code)
            if entry.expected.isUnknown {
                XCTAssertTrue(file.failureCode?.isUnknown ?? false)
                XCTAssertTrue(file.failureCode?.displayMessage.contains(entry.code) ?? false)
            } else {
                XCTAssertFalse(file.failureCode?.displayMessage.isEmpty ?? true)
            }
        }
    }

    private func checkFailureDetailsExposeLegacyUnitsAndRecoveryState() throws {
        let error = #"""
        {
          "code":"pair-failed",
          "details":{
            "reason":"legacy-service-conflict",
            "phase":"pair",
            "expectedName":"pi-adaptor",
            "actualName":"pi-host",
            "expectedVersion":"2.0.1",
            "actualVersion":"0.21.0",
            "unitName":"pi-adaptor.service",
            "port":43871,
            "legacyUnits":[
              {
                "unit":"pi-host.service",
                "originalActive":true,
                "originalEnabled":true,
                "portOccupied":true
              }
            ]
          }
        }
        """#
        let file = try decode(step: "pair", status: "failed", error: error)
        let details = try XCTUnwrap(file.failureDetails)
        XCTAssertEqual(details.legacyUnits.count, 1)
        XCTAssertEqual(details.legacyUnits[0].unit, "pi-host.service")
        XCTAssertEqual(details.legacyUnits[0].originalActive, true)
        XCTAssertEqual(details.legacyUnits[0].originalEnabled, true)
        XCTAssertTrue(details.displayText?.contains("Legacy 服务：pi-host.service") ?? false)
        XCTAssertTrue(details.displayText?.contains("原 active=true") ?? false)
    }

    private func checkFailureDetailsExposeRollbackStepAndServerDiagnostics() throws {
        let error = #"""
        {
          "code":"rollback-failed",
          "details":{
            "reason":"install-failed（回滚失败：restore-install）",
            "phase":"activate",
            "installDirectory":"/home/ubuntu/.pi-adaptor/releases/2.0.2-5ca90a4",
            "rollback":"failed",
            "rollbackStep":"restore-install",
            "serverArch":"aarch64",
            "nodeVersion":"v20.11.1"
          }
        }
        """#
        let file = try decode(step: "activate", status: "failed", error: error)
        let details = try XCTUnwrap(file.failureDetails)
        XCTAssertEqual(details.rollbackStep, "restore-install")
        XCTAssertEqual(details.serverArch, "aarch64")
        XCTAssertEqual(details.nodeVersion, "v20.11.1")
        let text = try XCTUnwrap(details.displayText)
        XCTAssertTrue(text.contains("原因：install-failed"))
        XCTAssertTrue(text.contains("回滚失败于：restore-install"))
        XCTAssertTrue(text.contains("服务器架构：aarch64"))
        XCTAssertTrue(text.contains("服务器 Node：v20.11.1"))
    }

    private func checkAC01_9_clientSideFailureCodesAreDistinctFromUpstream() {
        XCTAssertEqual(BootstrapFailureCode.upstreamCodes.count, 22, "安装脚本失败码应包含运行版本保护")
        XCTAssertEqual(BootstrapFailureCode.clientSideCodes.count, 4)
        XCTAssertEqual(
            BootstrapFailureCode.clientSideCodes.map(\.rawValue),
            ["platform-unsupported", "pair-failed", "unit-failed", "verify-device-failed"]
        )
        for code in BootstrapFailureCode.upstreamCodes {
            XCTAssertFalse(code.isClientSide, "\(code.rawValue) 不应被标成客户端侧码")
            XCTAssertEqual(BootstrapFailureCode(raw: code.rawValue), code)
        }
        for code in BootstrapFailureCode.clientSideCodes {
            XCTAssertTrue(code.isClientSide)
            XCTAssertEqual(BootstrapFailureCode(raw: code.rawValue), code)
        }
        // 每个已知码都有中文说明
        for code in BootstrapFailureCode.upstreamCodes + BootstrapFailureCode.clientSideCodes {
            XCTAssertTrue(
                code.displayMessage.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
                "失败码需要中文说明：\(code.rawValue)"
            )
        }
    }

    // MARK: - 架构映射与产物名（AC-01.5 / AC-01.6）

    private func checkAC01_5_onlySupportedLinuxTargetsSelectArtifacts() {
        let cases: [(machines: [String], target: BootstrapArtifactTarget, artifact: String)] = [
            (["x86_64", "amd64", "X86_64"], .linuxX64, "pi-adaptor-0.21.0-linux-x64.tar.gz"),
            (["aarch64", "arm64", "AARCH64"], .linuxArm64, "pi-adaptor-0.21.0-linux-arm64.tar.gz"),
        ]
        for (machines, target, artifact) in cases {
            for machine in machines {
                XCTAssertEqual(BootstrapPlatformProbe.decide(unameSystem: "Linux", unameMachine: machine),
                               .supported(target), "uname -m=\(machine)")
            }
            XCTAssertEqual(BootstrapPlatformProbe.artifactName(version: "0.21.0", target: target), artifact)
        }

        do {
            let cases = ["armv7l", "i686", "armv6l", ""].map { ("Linux", $0, "x86_64 / arm64") }
                + [("Darwin", "arm64", "仅支持 Linux")]
            for (system, machine, hint) in cases {
                let label = "uname=\(system) \(machine)"
                let decision = BootstrapPlatformProbe.decide(unameSystem: system, unameMachine: machine)
                XCTAssertFalse(decision.shouldDownload, label)
                XCTAssertEqual(decision.failureCode, .platformUnsupported, label)
                guard case let .unsupported(reason) = decision else {
                    XCTFail("应判定为不支持：\(label)")
                    continue
                }
                XCTAssertTrue(reason.message.contains(hint), "\(label)：\(reason.message)")
            }
        }
    }

    // MARK: - 停滞判定（AC-01.1、契约 §5.3 第 2 条）

    private func checkAC01_1_stallThresholdIsFiveMinutes() {
        XCTAssertEqual(BootstrapStallDetector.defaultThreshold, 300)
        let since = Date(timeIntervalSince1970: 0)
        XCTAssertNil(BootstrapStallDetector.stallMessage(unchangedSince: since, now: since.addingTimeInterval(299)))
        XCTAssertNotNil(BootstrapStallDetector.stallMessage(unchangedSince: since, now: since.addingTimeInterval(300)))

        let start = Date(timeIntervalSince1970: 1_000_000)
        var detector = BootstrapStallDetector()
        XCTAssertEqual(detector.observe(sample(step: .download, bytes: 0, at: start)), .progressing)
        XCTAssertEqual(detector.observe(sample(step: .download, bytes: 0, at: start.addingTimeInterval(299))), .progressing)

        let stalled = detector.observe(sample(step: .download, bytes: 0, at: start.addingTimeInterval(300)))
        guard case let .stalled(unchangedSince, message) = stalled else {
            return XCTFail("连续 5 分钟无变化应判定为停滞")
        }
        XCTAssertEqual(unchangedSince, start)
        XCTAssertTrue(message.contains("可以重试"), "提示文案需给出下一步：\(message)")
    }

    private func checkAC01_1_stallResetsWhenProgressResumes() {
        let start = Date(timeIntervalSince1970: 2_000_000)
        var detector = BootstrapStallDetector()
        detector.observe(sample(step: .download, bytes: 0, at: start))
        // 4 分钟后 downloadedBytes 前进 → 基线刷新
        XCTAssertEqual(
            detector.observe(sample(step: .download, bytes: 1_024, at: start.addingTimeInterval(240))),
            .progressing
        )
        // 再过 1 分钟（总 5 分钟，但距基线仅 60 秒）不算停滞
        XCTAssertEqual(
            detector.observe(sample(step: .download, bytes: 1_024, at: start.addingTimeInterval(300))),
            .progressing
        )
        // 步骤变化同样刷新基线
        XCTAssertEqual(
            detector.observe(sample(step: .verify, bytes: 1_024, at: start.addingTimeInterval(360))),
            .progressing
        )
        guard case .stalled = detector.observe(sample(step: .verify, bytes: 1_024, at: start.addingTimeInterval(660))) else {
            return XCTFail("步骤停在 verify 且字节数未变，5 分钟后应判定停滞")
        }
    }

    private func checkAC01_1_progressSampleUsesStepAndDownloadedBytesOnly() {
        let file = BootstrapStateFile(
            attemptId: "boot_1",
            step: .download,
            status: .running,
            artifact: BootstrapArtifactInfo(downloadedBytes: 4_096)
        )
        let sample = file.progressSample(at: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(sample.step, .download)
        XCTAssertEqual(sample.downloadedBytes, 4_096)
    }

    // MARK: - 工具

    private func state(step: BootstrapStep, attemptId: String, status: BootstrapStatus = .running) -> BootstrapStateFile {
        BootstrapStateFile(attemptId: attemptId, step: step, status: status)
    }

    private func sample(step: BootstrapStep, bytes: Int, at date: Date) -> BootstrapProgressSample {
        BootstrapProgressSample(step: step, downloadedBytes: bytes, observedAt: date)
    }

    private func decode(step: String, status: String, error: String) throws -> BootstrapStateFile {
        let json = """
        {"version":1,"attemptId":"boot_1","step":"\(step)","status":"\(status)","error":\(error),"updatedAt":"2026-01-01T10:15:00Z"}
        """
        return try JSONDecoder().decode(BootstrapStateFile.self, from: Data(json.utf8))
    }
}
