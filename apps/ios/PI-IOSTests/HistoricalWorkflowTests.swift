import Foundation
import PIHistoryTestSupport
import PIiOSCore
import PIiOSNet
import XCTest
@testable import PI_IOS

@MainActor
final class HistoricalWorkflowTests: XCTestCase {
    func testOfflineSearchFiltersTitlesAndProjectsAndRestoresTheStoredCollapse() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let count = random.int(in: 2...14)
            let selected = random.int(in: 0...(count - 1))
            let tag = random.pick(["Disk-ß", "Case-混合", "Mac-🍎"])
            let names = (0..<count).map { "标题 \($0 == selected ? tag : "普通") / \($0)" }
            let group = "工作区 Project-\(trial.index)"
            let storedCollapsed = random.bool()
            for scenario in 0..<4 {
                let needle = [tag, "Project-\(trial.index)", "找不到-🪐", ""][scenario]
                let raw = "\n \(needle.replacingOccurrences(of: "Case", with: "CASE").replacingOccurrences(of: "Project", with: "PROJECT")) \t"
                let normalized = SidebarFilterPolicy.normalizedQuery(raw)
                let hits = names.indices.filter { SidebarFilterPolicy.matches(title: names[$0], projectName: group, query: raw) }
                let expected = scenario == 0 ? [selected] : (scenario == 2 ? [] : Array(names.indices))
                let label = "\(trial.label) search=\(scenario)"
                XCTAssertEqual(hits, expected, label)
                XCTAssertEqual(SidebarFilterPolicy.keepsGroup(projectName: group, sessionTitles: names, query: raw), !expected.isEmpty, label)
                XCTAssertEqual(SidebarFilterPolicy.isCollapsed(storedCollapsed: storedCollapsed, query: normalized), scenario == 3 && storedCollapsed, label)
                XCTAssertEqual(SidebarFilterPolicy.canToggleGroup(query: normalized), scenario == 3, label)
            }
        }
    }

    func testSkillInstallationAcceptsOneRequestAndDistinguishesRefreshFailureFromInstallFailure() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let request = SkillInstallRequest(sourceType: "git", location: " https://skills.invalid/\(trial.index) ",
                                              subdir: " Tools ", reference: " release-\(trial.index) ",
                                              referenceType: .tag, replace: random.bool())
            let edited = SkillInstallRequest(sourceType: "directory", location: "/fixture/\(random.int(in: 0...9))")
            var machine = SkillInstallMachine()
            XCTAssertFalse(machine.begin(.init(sourceType: "git", location: "\n \t")), trial.label)
            XCTAssertTrue(machine.begin(request), trial.label)
            for _ in 0..<random.int(in: 1...20) {
                XCTAssertFalse(machine.begin(edited), trial.label)
                XCTAssertEqual(machine.phase.request, request, trial.label)
            }
            if trial.index.isMultiple(of: 2) {
                machine.installFailed("copy interrupted")
                XCTAssertEqual(machine.phase, .failed(message: "copy interrupted"), trial.label)
                XCTAssertFalse(machine.listRefreshSucceeded(), trial.label)
                XCTAssertTrue(machine.begin(request), "\(trial.label) retry original")
            }
            machine.installSucceeded()
            XCTAssertFalse(machine.begin(edited), trial.label)
            if random.bool() {
                machine.listRefreshFailed("temporarily offline")
                XCTAssertTrue(machine.phase.isInstalledPendingListRefresh, trial.label)
                XCTAssertEqual(machine.phase.statusMessage, "temporarily offline", trial.label)
                XCTAssertFalse(machine.listRefreshSucceeded(), trial.label)
                XCTAssertTrue(machine.beginListRefreshRetry(), trial.label)
                XCTAssertFalse(machine.beginListRefreshRetry(), trial.label)
                XCTAssertFalse(machine.begin(edited), trial.label)
            }
            XCTAssertTrue(machine.listRefreshSucceeded(), trial.label)
            XCTAssertEqual(machine.phase, .idle, trial.label)
            XCTAssertFalse(machine.listRefreshSucceeded(), trial.label)
        }
    }

    func testHostSaveUsesTheSubmittedIdentityAndFencesLateCredentialChanges() throws {
        let run = try HistoryStressRun()
        let id = UUID(uuidString: "00000000-0000-4000-8000-000000000031")!
        for trial in run.trials {
            var random = trial.random
            let current = random.bool()
            let existing = HostRecord(id: id, name: "Original", host: "host-\(trial.index).invalid",
                                      port: random.int(in: 1...65_534), username: "tester", authKind: .password,
                                      createdAt: Date(timeIntervalSince1970: 0), isCurrent: current)
            var draft = HostDraft(record: existing)
            let edit = trial.index % 5
            switch edit {
            case 0: draft.name = "  Display \(trial.index)  "
            case 1: draft.host = "replacement.invalid"
            case 2: draft.port = String(existing.port + 1)
            case 3: draft.secret = "fixture-\(random.int(in: 0...1000))"
            default: draft.username = "another-user"
            }
            let original = draft
            let stored = "cached-\(trial.index)"
            let credential = SSHCredential.password(draft.secret.isEmpty ? stored : draft.secret)
            let account = "\(draft.username)@\(draft.host):\(draft.port)"
            let intent = HostSaveIntent.freeze(hostID: id, draft: draft, existing: existing, account: account, credential: credential)
            draft.host = "Edited after submit"
            draft.port = "no longer valid"
            draft.secret = "next submission"
            let reconnect = current && edit != 0
            XCTAssertEqual(intent.draft, original, trial.label)
            XCTAssertEqual(intent.account, account, trial.label)
            XCTAssertEqual(intent.credential, credential, trial.label)
            XCTAssertFalse(intent.requiresSecret, trial.label)
            XCTAssertEqual(intent.requiresReconnect, reconnect, trial.label)
            XCTAssertEqual(intent.canApplyIdentityChange(identityGeneration: nil) { _ in true }, !reconnect, trial.label)
            let generation = random.int(in: 1...1000)
            XCTAssertTrue(intent.canApplyIdentityChange(identityGeneration: generation) { $0 == generation }, trial.label)
            XCTAssertEqual(intent.canApplyIdentityChange(identityGeneration: generation) { $0 == generation + 1 }, !reconnect, trial.label)
        }
    }

    func testProviderSaveFreezesOneNormalizedKeyForTheRequestAndLocalReceipt() throws {
        let run = try HistoryStressRun()
        let id = UUID(uuidString: "00000000-0000-4000-8000-000000000032")!
        for trial in run.trials {
            var random = trial.random
            let padding = random.pick([" ", "\t", "\n", "\u{00a0}", "\u{feff}"])
            let value: String? = random.pick([nil, "", "fixture-\(trial.index)-🔑"])
            var draft = value.map { padding + $0 + padding }
            let submitted = draft ?? ""
            let create = random.bool()
            let intent = ProviderSaveIntent(kind: create ? .create : .update(providerId: "provider"), hostID: id,
                                            name: "name", baseURL: "https://model.invalid", models: [], apiKey: draft)
            draft = "subsequent edit-\(trial.index)"
            let replacement = value == "" ? nil : value
            XCTAssertEqual(intent.hostID, id, trial.label)
            XCTAssertEqual(intent.requestAPIKey, replacement, trial.label)
            XCTAssertEqual(intent.keychainAPIKey, replacement, trial.label)
            XCTAssertEqual(intent.updateInput().apiKey, replacement, trial.label)
            XCTAssertEqual(intent.createRejection != nil, create && replacement == nil, trial.label)
            XCTAssertTrue(intent.apiKeyDraftIsUnchanged(submitted), trial.label)
            XCTAssertFalse(intent.apiKeyDraftIsUnchanged(try XCTUnwrap(draft, trial.label)), trial.label)
        }
    }

    func testRepairEntryRespondsToDeviceRejectionButNotSSHLoginOrTransportFailure() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let category = random.pick([ConnectionFailureCategory.tcp, .offline, .hostKey, .protocol, .rateLimited])
            let transient = RouteFailure(route: .ssh, phase: .handshaking(.ssh), category: category)
            var status = ConnectionStatus()
            let expected: PairingAuthFailure
            switch trial.index % 5 {
            case 0:
                status.sshFailure = transient
                expected = .none
            case 1:
                status.sshFailure = .init(route: .ssh, phase: .authenticating(.ssh), category: .authentication)
                expected = .none
            case 2:
                status.directFailure = .init(route: .direct, phase: .authenticating(.direct), category: .authentication)
                status.sshFailure = transient
                expected = .tokenUnauthorized
            case 3:
                status.sshFailure = .init(route: .ssh, phase: .online(.ssh), category: .authentication)
                expected = .tokenUnauthorized
            default:
                status.directFailure = .init(route: .direct, phase: .online(.direct), category: .authentication)
                status.sshFailure = .init(route: .ssh, phase: .online(.ssh), category: .deviceRevoked)
                expected = .deviceRevoked
            }
            let classified = PairingEntryPolicy.authFailure(from: status)
            XCTAssertEqual(classified, expected, trial.label)
            for hasToken in [false, true] {
                let paired = random.bool()
                let display = PairingEntryPolicy(hasDeviceToken: hasToken, isPaired: paired, authFailure: classified)
                XCTAssertEqual(display.showsRepairEntry, hasToken, trial.label)
                XCTAssertEqual(display.isRepairPromoted, hasToken && expected != .none, trial.label)
                XCTAssertEqual(display.shouldShowSettingsRepairRow, !paired || expected != .none, trial.label)
            }
        }
    }

    func testRunningToolShowsActivityBeforeItsFirstOutputAndStopsAtCompletion() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let controller = SessionController(requestKeys: SessionRequestKeyStore(fileURL: nil))
            let view = ConversationScreen(session: controller)
            let count = random.int(in: 1...32)
            controller.runningTurnId = "turn-\(trial.index)"
            XCTAssertTrue(controller.isTurnRunning, trial.label)
            XCTAssertEqual(view.streamingStatusText, "运行中", trial.label)
            controller.view.activeItems = (0..<count).map { RACPItem(id: "item-\($0)", payload: .null) }
            controller.runningTurnId = nil
            XCTAssertTrue(controller.isTurnRunning, trial.label)
            XCTAssertEqual(view.streamingStatusText, "运行中 · \(count) 条", trial.label)
            controller.view.activeItems = []
            XCTAssertFalse(controller.isTurnRunning, trial.label)
        }
    }
}
