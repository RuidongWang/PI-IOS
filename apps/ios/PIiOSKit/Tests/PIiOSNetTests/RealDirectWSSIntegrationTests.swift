import Darwin
import Foundation
import PIiOSCore
import XCTest

@testable import PIiOSNet

final class RealDirectWSSIntegrationTests: XCTestCase {
    func testRealDirectWSSAuthenticatesAndListsProjectsWithoutSSH() async throws {
        try await withLocalServer(scenario: "reply", verify: Self.verifyModelTurns)
    }

    func testPersistentEditSupersedesPendingApprovalOverDirectWSS() async throws {
        try await withLocalServer(scenario: "persistent", verify: Self.verifyPersistentEdit)
    }

    private func withLocalServer(
        scenario: String,
        verify: (RACPClient, AsyncStream<RACPClientUpdate>, DirectIOSServerProcess.Payload) async throws -> Void
    ) async throws {
        var environment = ProcessInfo.processInfo.environment
        environment["DIRECT_IOS_SCENARIO"] = scenario
        for tool in ["node", "pnpm", "openssl"] {
            guard DirectIOSServerProcess.executable(named: tool, environment: environment) != nil else {
                throw XCTSkip("缺少 \(tool)，无法执行本地真实 iOS↔adaptor WSS 集成测试")
            }
        }
        let pnpm = try XCTUnwrap(
            DirectIOSServerProcess.executable(named: "pnpm", environment: environment)
        )
        let repositoryRoot = Self.repositoryRoot
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: repositoryRoot.appendingPathComponent("apps/pi-adaptor/package.json").path
            ),
            "#filePath 推导的 repo 根目录无效：\(repositoryRoot.path)"
        )

        let launched = try DirectIOSServerProcess.launch(
            repositoryRoot: repositoryRoot,
            pnpm: pnpm,
            environment: environment
        )
        let server = launched.server
        defer { server.close() }
        let fixture = launched.payload

        let endpoint = try XCTUnwrap(
            URL(string: "wss://127.0.0.1:\(fixture.directPort)/v1/racp/ws")
        )
        let configuration = RACPConfiguration(
            ssh: nil,
            hostPort: nil,
            deviceToken: fixture.deviceToken,
            connectionPreference: .directPreferred,
            direct: DirectRACPConfiguration(
                endpoint: endpoint,
                certificateSHA256: fixture.certificateSha256,
                adaptorHostId: fixture.hostId
            )
        )
        // 生产 LiveRACPConnectionFactory 会创建 DirectRACPWebSocket；这里不注入任何 socket/factory。
        let client = RACPClient(
            configuration: configuration,
            confirmer: RejectHostKey()
        )

        do {
            let updates = await client.start()
            let status = try await Self.waitForDirectOnline(client)
            XCTAssertEqual(status.activeRoute, .direct)
            XCTAssertNil(status.directFailure)
            XCTAssertNil(status.sshFailure)

            // online(.direct) 的前置已经包含真实 WSS 上的认证 ping、pong 和 ping.hostId 核对。
            try await client.ping()
            let projects = try await client.listProjects(timeout: 10)
            XCTAssertTrue(projects.isEmpty, "临时 adaptor 数据目录不应包含预存项目")
            try await verify(client, updates, fixture)
            await client.stop()
        } catch {
            await client.stopBestEffort()
            throw error
        }

        let stopped = await client.connectionStatus()
        XCTAssertEqual(stopped.phase, .offline)
    }

    private static func verifyModelTurns(
        client: RACPClient,
        updates: AsyncStream<RACPClientUpdate>,
        fixture: DirectIOSServerProcess.Payload
    ) async throws {
        let project = try await client.registerProject(path: fixture.projectPath)
        let session = try await client.createSession(
            projectId: project.id, providerId: fixture.providerID, modelId: fixture.modelID
        )
        try await client.attach(sessionId: session.id)
        let successful = try await client.startTurn(
            sessionId: session.id, text: "Receive a local reply", admission: nil, idempotencyKey: "direct-reply"
        )
        let failed = try await client.startTurn(
            sessionId: session.id, text: "Observe a local upstream refusal", admission: .queue, idempotencyKey: "direct-failure"
        )
        XCTAssertTrue(successful.accepted)
        XCTAssertTrue(failed.accepted)
        let events = try await collectTurnEvents(updates, turnIDs: [successful.turn.id, failed.turn.id])
        let reply = "Reply through direct WSS"
        let successfulEvents = events.filter { $0.payload.value(at: ["turnId"])?.stringValue == successful.turn.id }
        let deltas = successfulEvents.filter { $0.kind == "item.delta" }.compactMap {
            $0.payload.value(at: ["payload", "delta"])?.stringValue
        }.joined()
        XCTAssertEqual(deltas, reply)
        XCTAssertTrue(successfulEvents.contains { $0.kind == "item.completed" && $0.item?.role == "assistant" && $0.item?.text == reply })
        XCTAssertEqual(successfulEvents.last?.kind, "turn.completed")

        let failureEvents = events.filter { $0.payload.value(at: ["turnId"])?.stringValue == failed.turn.id }
        XCTAssertEqual(failureEvents.last?.kind, "turn.failed")
        XCTAssertEqual(try String(contentsOfFile: fixture.upstreamFailurePath, encoding: .utf8), "401")
        XCTAssertEqual(failureEvents.last?.payload.value(at: ["payload", "error"])?.stringValue,
                       "Agent turn failed; sensitive error details withheld")
        let view = await client.sessionView()
        XCTAssertTrue(view.items.contains { $0.role == "assistant" && $0.text == reply })
        XCTAssertEqual(view.lastTurnFailure, .execution(turnID: failed.turn.id))
        XCTAssertNil(view.runningTurnId)
    }

    private static func verifyPersistentEdit(
        client: RACPClient, updates: AsyncStream<RACPClientUpdate>, fixture: DirectIOSServerProcess.Payload
    ) async throws {
        let project = try await client.registerProject(path: fixture.projectPath)
        let session = try await client.createSession(
            projectId: project.id, providerId: fixture.providerID, modelId: fixture.modelID, permissionMode: .ask
        )
        let id = session.id
        try await client.attach(sessionId: id)
        var options = RACPPersistentOptions()
        options.acceptanceCriteria = ["include B"]
        let started = try await client.startTurn(sessionId: id, text: "Write B", admission: nil,
                                                 idempotencyKey: "direct-persistent", persistent: options)
        let turnID = started.turn.id
        try await withNetworkDeadline(seconds: 20, timeoutError: {
            DirectIOSServerError(description: "等待审批撤销或持续任务结束超时")
        }) { () async throws -> Void in
            var approvalID: String?
            var resolved = false
            for await update in updates {
                guard case .event(let event) = update,
                      event.payload.value(at: ["turnId"])?.stringValue == turnID else { continue }
                switch event.kind {
                case "approval.requested":
                    XCTAssertNil(approvalID)
                    let requestID = try XCTUnwrap(event.payload.value(at: ["payload", "approval", "id"])?.stringValue)
                    approvalID = requestID
                    let budget = try await client.updatePersistent(
                        sessionID: id, turnID: turnID, revision: 0, changes: ["budget": .object(["maxRequests": .number(8)])],
                        idempotencyKey: "direct-budget"
                    )
                    XCTAssertEqual(budget.persistent?.budgetOverrides?.maxRequests, 8)
                    let pending = await client.sessionView().pendingApprovals
                    XCTAssertEqual(pending.map(\.id), [requestID])
                    do {
                        _ = try await client.updatePersistent(sessionID: id, turnID: turnID, revision: 0,
                            changes: ["goal": .string("Stale edit")], idempotencyKey: "direct-stale")
                        XCTFail("过期版本不应覆盖已确认的预算")
                    } catch RACPClientError.server(code: .conflict, message: _) {}
                    let edited = try await client.updatePersistent(sessionID: id, turnID: turnID, revision: 1,
                        changes: ["goal": .string("Write C"), "acceptanceCriteria": .array([.string("include C")])],
                        idempotencyKey: "direct-edit")
                    XCTAssertEqual(edited.persistent?.revision, 2)
                case "approval.resolved":
                    XCTAssertNotNil(approvalID)
                    XCTAssertEqual(event.payload.value(at: ["payload", "approvalId"])?.stringValue, approvalID)
                    XCTAssertEqual(event.payload.value(at: ["payload", "status"])?.stringValue, "superseded")
                    resolved = true
                case "turn.completed":
                    XCTAssertTrue(resolved)
                    return
                case "turn.failed", "turn.interrupted", "turn.canceled":
                    throw DirectIOSServerError(description: "旧审批不应终止修改后的任务：\(event.kind ?? "")")
                default: continue
                }
            }
            throw DirectIOSServerError(description: "任务结束前连接已关闭")
        }
        let final = try await client.taskStatus(sessionID: id, turnID: turnID)
        XCTAssertEqual(final.status, "completed")
        let state = try XCTUnwrap(final.persistent)
        XCTAssertEqual(state.original?.goal, "Write B")
        XCTAssertEqual(state.goal, "Write C")
        XCTAssertEqual(state.criteria, ["include C"])
        XCTAssertEqual(state.budgetOverrides?.maxRequests, 8)
        let view = await client.sessionView()
        XCTAssertTrue(view.pendingApprovals.isEmpty)
        XCTAssertTrue(view.items.contains { $0.role == "assistant" && $0.text == "C" })
    }

    private static func collectTurnEvents(
        _ updates: AsyncStream<RACPClientUpdate>, turnIDs: Set<String>
    ) async throws -> [RACPEvent] {
        try await withNetworkDeadline(seconds: 20, timeoutError: {
            DirectIOSServerError(description: "等待真实 WSS 轮次终态超时")
        }) {
            var pending = turnIDs
            var events: [RACPEvent] = []
            for await update in updates {
                guard case .event(let event) = update,
                      let kind = event.kind,
                      let turnID = event.payload.value(at: ["turnId"])?.stringValue,
                      turnIDs.contains(turnID) else { continue }
                events.append(event)
                if ["turn.completed", "turn.failed", "turn.interrupted", "turn.canceled"].contains(kind) {
                    pending.remove(turnID)
                    if pending.isEmpty { return events }
                }
            }
            throw DirectIOSServerError(description: "真实 WSS 在轮次终态前关闭")
        }
    }

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func waitForDirectOnline(
        _ client: RACPClient,
        timeout: TimeInterval = 20
    ) async throws -> ConnectionStatus {
        let deadline = ContinuousClock.now + .seconds(timeout)
        var status = await client.connectionStatus()
        while status.phase != .online(.direct), ContinuousClock.now < deadline {
            if status.phase == .failed {
                throw DirectIOSServerError(description: "真实 direct 连接失败，最后状态：\(status)")
            }
            try await Task.sleep(for: .milliseconds(20))
            status = await client.connectionStatus()
        }
        guard status.phase == .online(.direct) else {
            throw DirectIOSServerError(description: "等待真实 direct online 超时，最后状态：\(status)")
        }
        return status
    }
}


private struct DirectIOSServerError: Error, CustomStringConvertible {
    let description: String
}

private final class DirectIOSServerProcess: @unchecked Sendable {
    struct Payload: Decodable {
        let hostId: String
        let directPort: Int
        let certificateSha256: String
        let deviceToken: String
        let projectPath: String
        let providerID: String
        let modelID: String
        let upstreamFailurePath: String

        func validate() throws {
            guard !hostId.isEmpty,
                  (1...65_535).contains(directPort),
                  certificateSha256.count == 64,
                  certificateSha256 == certificateSha256.lowercased(),
                  certificateSha256.allSatisfy(\.isHexDigit),
                  deviceToken.hasPrefix("pdt2."),
                  !deviceToken.contains(where: \.isWhitespace),
                  projectPath.hasPrefix("/"),
                  !providerID.isEmpty,
                  !modelID.isEmpty,
                  upstreamFailurePath.hasPrefix("/")
            else {
                throw DirectIOSServerError(description: "Node fixture 首行 JSON 字段无效")
            }
        }
    }

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let startupSemaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var startupResult: Result<Payload, Error>?
    private var launched = false
    private var closed = false

    static func executable(named name: String, environment: [String: String]) -> URL? {
        let searchPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for component in searchPath.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = component.isEmpty ? "." : String(component)
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func launch(
        repositoryRoot: URL,
        pnpm: URL,
        environment: [String: String]
    ) throws -> (server: DirectIOSServerProcess, payload: Payload) {
        let server = DirectIOSServerProcess()
        server.configure(repositoryRoot: repositoryRoot, pnpm: pnpm, environment: environment)
        do {
            try server.process.run()
            server.lock.withLock { server.launched = true }
        } catch {
            throw DirectIOSServerError(description: "无法启动 pnpm fixture：\(error.localizedDescription)")
        }

        guard server.startupSemaphore.wait(timeout: .now() + 30) == .success else {
            server.close()
            throw DirectIOSServerError(description: "等待 Node fixture 首行 JSON 超时")
        }
        do {
            let payload = try server.payloadAfterStartup()
            server.stdoutPipe.fileHandleForReading.readabilityHandler = nil
            return (server, payload)
        } catch {
            server.close()
            throw error
        }
    }

    func close() {
        let wasLaunched = lock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return launched
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        guard wasLaunched else { return }

        if process.isRunning {
            process.terminate() // SIGTERM：Node fixture 关闭两个 listener 并删除临时目录。
        }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }

    private func configure(
        repositoryRoot: URL,
        pnpm: URL,
        environment: [String: String]
    ) {
        process.executableURL = pnpm
        process.arguments = [
            "--dir", "apps/pi-adaptor",
            "exec", "tsx", "test/fixtures/direct-ios-server.ts",
        ]
        process.currentDirectoryURL = repositoryRoot
        process.environment = environment
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receiveStdout(handle.availableData)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self.lock.withLock { self.stderrBuffer.append(data) }
        }
        process.terminationHandler = { [weak self] process in
            self?.completeStartup(.failure(DirectIOSServerError(
                description: "Node fixture 在输出启动 JSON 前退出（status \(process.terminationStatus)）"
            )))
        }
    }

    private func receiveStdout(_ data: Data) {
        guard !data.isEmpty else {
            completeStartup(.failure(DirectIOSServerError(
                description: "Node fixture stdout 在首行 JSON 前关闭\(stderrSummary())"
            )))
            return
        }
        let firstLine: Data? = lock.withLock {
            stdoutBuffer.append(data)
            guard let newline = stdoutBuffer.firstIndex(of: 0x0A) else { return nil }
            return Data(stdoutBuffer.prefix(upTo: newline))
        }
        guard let firstLine else { return }
        do {
            let payload = try JSONDecoder().decode(Payload.self, from: firstLine)
            try payload.validate()
            completeStartup(.success(payload))
        } catch {
            completeStartup(.failure(DirectIOSServerError(
                description: "无法解析 Node fixture 首行 JSON：\(error.localizedDescription)"
            )))
        }
    }

    private func completeStartup(_ result: Result<Payload, Error>) {
        let shouldSignal = lock.withLock { () -> Bool in
            guard startupResult == nil else { return false }
            startupResult = result
            return true
        }
        if shouldSignal { startupSemaphore.signal() }
    }

    private func payloadAfterStartup() throws -> Payload {
        let result = lock.withLock { startupResult }
        guard let result else {
            throw DirectIOSServerError(description: "Node fixture 启动结果缺失")
        }
        do {
            return try result.get()
        } catch {
            throw DirectIOSServerError(
                description: "\(error.localizedDescription)\(stderrSummary())"
            )
        }
    }

    private func stderrSummary() -> String {
        let text = lock.withLock {
            String(decoding: stderrBuffer, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return "" }
        return "；stderr：\(text.suffix(4_000))"
    }
}
