import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore

final class HistoricalConfigurationPropertyTests: XCTestCase {
    func testReleaseSelectionUsesNewestCompatibleStableVerifiedArtifactInAnyOrder() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let target: BootstrapArtifactTarget = random.bool() ? .linuxX64 : .linuxArm64
            let arch = target == .linuxX64 ? "linux-x64" : "linux-arm64"
            let otherArch = target == .linuxX64 ? "linux-arm64" : "linux-x64"
            let patch = random.int(in: 1...30)
            let version = "1.2.\(patch)"
            let artifact = "pi-adaptor-\(version)-\(arch).tar.gz"
            let checksum = String(repeating: random.pick(["a", "b", "f", "0"]), count: 64)
            func entry(_ next: Int, arch: String, draft: Bool = false, prerelease: Bool = false,
                       checksumFile: Bool = true, minimum: String = "1.0.0", prefix: String = "pi-adaptor-v") -> GitHubReleaseListEntry {
                let release = "1.2.\(next)"
                let name = "pi-adaptor-\(release)-\(arch).tar.gz"
                var assets: [GitHubReleaseListEntry.Asset] = [.init(name: name, digest: "sha256:\(checksum)")]
                if checksumFile { assets.append(.init(name: name + ".sha256")) }
                return .init(tagName: prefix + release, draft: draft, prerelease: prerelease, assets: assets,
                             body: "release notes\n<!-- pi-ios-min-version: \(minimum) -->")
            }
            let rejected = [entry(patch + 1, arch: arch, draft: true), entry(patch + 2, arch: arch, prerelease: true),
                            entry(patch + 3, arch: otherArch), entry(patch + 4, arch: arch, checksumFile: false),
                            entry(patch + 5, arch: arch, minimum: "2.0.1"), entry(patch + 6, arch: arch, prefix: "ios-v")]
            func select(_ entries: [GitHubReleaseListEntry]) -> AdaptorReleaseCandidate? {
                AdaptorReleaseSelection.latest(from: entries, target: target, clientVersion: "2.0.0", minimumHostVersion: "1.0.0")
            }
            XCTAssertNil(select(rejected), trial.label)
            var list = rejected + [entry(patch - 1, arch: arch), entry(patch, arch: arch, minimum: "2.0.0")]
            list.shuffle(using: &random)
            let best = try XCTUnwrap(select(list), trial.label)
            XCTAssertEqual(best.version, version, trial.label)
            XCTAssertEqual(best.artifactName, artifact, trial.label)
            XCTAssertEqual(best.pinnedChecksum, checksum, trial.label)
            XCTAssertTrue(best.checksumURL.hasSuffix("/pi-adaptor-v\(version)/\(artifact).sha256"), trial.label)
        }
    }

    func testInstallCommitBelongsToTheFrozenIdentityAndReportsItsPersistenceError() throws {
        let run = try HistoryStressRun()
        let hostIDs = [UUID(uuidString: "00000000-0000-0000-0000-000000000031")!, UUID(uuidString: "00000000-0000-0000-0000-000000000032")!]
        for trial in run.trials {
            var random = trial.random
            let sshPort = random.int(in: 1...65_534)
            let hostPort = random.int(in: 1...65_534)
            let generation = random.int(in: 0...1_000)
            let identity = "host:\(trial.index)"
            let original = InstallTargetSnapshot(hostID: hostIDs[0], host: "host.invalid", sshPort: sshPort,
                username: "pi", hostPort: nil, directEndpoint: nil, identityGeneration: generation)
            for field in 0...7 {
                let current = InstallTargetSnapshot(hostID: hostIDs[field == 1 ? 1 : 0], host: field == 2 ? "other.invalid" : "host.invalid",
                    sshPort: sshPort + (field == 3 ? 1 : 0), username: field == 4 ? "other" : "pi", hostPort: hostPort,
                    directEndpoint: field == 5 ? "wss://host.invalid" : nil, identityGeneration: generation + (field == 6 ? 1 : 0))
                let saved = field == 7 ? "different" : random.pick([identity, nil, ""])
                XCTAssertEqual(BootstrapInstallCommitPolicy.canCommit(expected: original, current: current,
                    existingAdaptorHostId: saved, committedAdaptorHostId: identity), field == 0, "\(trial.label) field=\(field)")
            }
            let reason = "disk error \(random.int(in: 1...9999))"
            XCTAssertEqual(BootstrapInstallCompletionPolicy.disposition(persisted: false, saveError: " \n\(reason)  "), .failed(reason: reason), trial.label)
            XCTAssertEqual(BootstrapInstallCompletionPolicy.disposition(persisted: true, saveError: nil), .succeeded, trial.label)
        }
    }

    func testProviderEditsPreserveOwnershipAndOnlySelectDeclaredThinkingLevels() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            var models = (0..<random.int(in: 2...12)).map { index in
                ProviderModelSpec(id: "model-\(trial.index)-\(index)", contextWindow: 65_536, maxTokens: 4_096, thinkingLevels: [])
            }
            models.shuffle(using: &random)
            let owner = models[0].id
            let switched = models[1].id
            func selection(_ explicit: String?, _ previous: String?, only: Bool = false, server: Bool = true) -> String? {
                ProviderDefaultModelRecorder.resolvedDefaultModelID(explicit: explicit, previous: previous, models: models,
                    serverDefaultSet: server, isOnlyProviderOnHost: only)
            }
            XCTAssertNil(selection(nil, nil), trial.label)
            XCTAssertEqual(selection(nil, owner), owner, trial.label)
            XCTAssertEqual(selection(switched, owner), switched, trial.label)
            models.removeFirst()
            XCTAssertEqual(selection(nil, owner), switched, trial.label)
            XCTAssertNil(selection("absent", nil), trial.label)
            XCTAssertEqual(selection(nil, nil, only: true), switched, trial.label)
            XCTAssertNil(selection(nil, nil, only: true, server: false), trial.label)
            models.removeAll()
            XCTAssertNil(selection(nil, owner), trial.label)

            let all = RACPThinkingLevel.allCases
            var declared = all.filter { _ in random.bool() }
            declared.shuffle(using: &random)
            let current: RACPThinkingLevel? = random.bool() ? random.pick(all) : nil
            let defaultLevel = random.pick(all)
            let support = ThinkingLevelSupport(declared: declared, defaultLevel: defaultLevel)
            let resolved = ThinkingLevelPolicy.resolve(current: current, support: support)
            let expected = [current, defaultLevel, declared.first].compactMap { $0 }.first { declared.contains($0) }
            XCTAssertEqual(resolved.level, expected, trial.label)
            XCTAssertEqual(ThinkingLevelPolicy.showsPicker(support), !declared.isEmpty, trial.label)
            XCTAssertEqual(resolved.didFallback, expected != nil && expected != current, trial.label)
        }
    }

    func testDeleteReceiptsDistinguishAlreadyAbsentFromUnknownOrFailedRemoval() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let target = String(format: "00000000-0000-0000-0000-%012d", trial.index)
            let detail = #"{"ok":false,"code":"DEFAULT_TRANSFER_ORDER_UNKNOWN","removed":{"providerId":"\#(target)","secretCleared":true},"defaultTransfer":{"state":"not_transferred","reason":"order_unknown","orderingBasis":"none"}}"#
            let variants = [(#"{"ok":false,"code":"NOT_FOUND"}"#, true, false), (detail, true, true),
                            (#"{"ok":false,"code":"RESULT_UNKNOWN"}"#, false, false),
                            (#"{"ok":false,"code":"REMOVE_FAILED"}"#, false, false),
                            (#"{"ok":false,"code":"DEFAULT_TRANSFER_ORDER_UNKNOWN"}"#, false, false)]
            for (json, completed, needsAttention) in variants {
                let endings = ["\n", "\r", "\r\n"]
                for ending in endings {
                    let stdout = "diagnostic \(random.int(in: 1...999))" + ending + "PI_HOST_FAILED \(json)" + random.pick(endings) + "finished"
                    let outcome = ProviderDeletionOutcome(receipt: ProviderRemoveReceiptParser.parse(stdout: stdout, exitCode: 1))
                    let note = "\(trial.label) ending=\(ending.debugDescription) record=\(json)"
                    XCTAssertEqual(outcome.isCompleted, completed, note)
                    XCTAssertEqual(outcome.removesLocalRecord, completed, note)
                    XCTAssertEqual(outcome.clearsLocalKey, completed, note)
                    XCTAssertEqual(outcome.keepsRecoveryContext, !completed, note)
                    XCTAssertEqual(outcome.needsAttention, needsAttention, note)
                    if needsAttention { XCTAssertEqual(outcome, .defaultTransferOrderUnknown(removedProviderId: target, secretCleared: true), note) }
                }
            }
        }
    }

    func testProviderReceiptsSupportAllTerminalLineEndingsWithoutSplittingUnicodeData() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let token = "value\u{2028}\(random.int(in: 1...1_000))\u{2029}end"
            let uuid = String(format: "00000000-0000-0000-0000-%012d", trial.index)
            let imported = #"PI_HOST_PROVIDERS {"imported":[{"sourceId":"9f2c1a7b4e6d8053","providerId":"\#(token)"}],"skipped":[],"defaultSet":true}"#
            let binding = #"PI_HOST_BINDING {"sessionId":"\#(token)","pinned":{"providerId":null,"modelId":null,"thinkingLevel":null},"effective":null,"available":null,"unavailableReason":"unknown","checks":{"providerKnown":null,"providerEnabled":null,"modelsEmpty":null,"modelPresent":null,"secretPresent":null,"oauth":null,"pluginOwned":null,"secretMismatch":null},"unknownInputs":[],"consistency":{"reads":2,"snapshotStable":true},"isDefault":false,"revision":null,"sessionUpdatedAt":null,"maxAgeMs":10000,"observedAt":"2026-11-03T00:00:00Z"}"#
            let removed = #"PI_HOST_REMOVED {"providerId":"\#(uuid)","effect":"deleted","secretCleared":true,"remaining":0,"remainingEligible":0}"#
            let failure = #"PI_HOST_FAILED {"ok":false,"code":"\#(token)"}"#
            let endings = ["\r\n", "\n", "\r"]
            for before in endings {
                let after = random.pick(endings)
                let note = "\(trial.label) separators=\(before.debugDescription),\(after.debugDescription)"
                func output(_ frame: String) -> String { "progress\u{2028}not a record" + before + frame + after + "finished" }
                guard case .success(let summary) = ProviderImportReceiptParser.parse(stdout: output(imported), exitCode: 0),
                      case .success(let status) = ProviderBindingReceiptParser.parse(stdout: output(binding), exitCode: 0),
                      case .success(let deletion) = ProviderRemoveReceiptParser.parse(stdout: output(removed), exitCode: 0) else {
                    XCTFail("\(note) valid atomic JSON receipt must be accepted"); continue
                }
                XCTAssertEqual(summary.imported.map(\.providerId), [token], note)
                XCTAssertEqual(status.sessionId, token, note)
                XCTAssertEqual(deletion.providerId, uuid, note)
                let exit: Int32 = Int32(random.int(in: 1...127))
                guard case .unparseable = ProviderImportReceiptParser.parse(stdout: output(imported), exitCode: exit),
                      case .unparseable = ProviderBindingReceiptParser.parse(stdout: output(binding), exitCode: exit),
                      case .unparseable = ProviderRemoveReceiptParser.parse(stdout: output(removed), exitCode: exit) else {
                    XCTFail("\(note) a nonzero exit cannot confirm success"); continue
                }
                guard case .failure(let problem) = ProviderImportReceiptParser.parse(stdout: output(failure), exitCode: exit) else {
                    XCTFail("\(note) missing structured failure"); continue
                }
                XCTAssertEqual(problem.code, .unknown(token), note)
                XCTAssertEqual(ProviderBindingReceiptParser.parse(stdout: output(failure), exitCode: exit), .failure(.unknown(token)), note)
                XCTAssertEqual(ProviderRemoveReceiptParser.parse(stdout: output(failure), exitCode: exit), .failure(.unknown(token)), note)
            }
        }
    }
}
